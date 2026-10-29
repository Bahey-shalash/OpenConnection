import XCTest
import Foundation
import Darwin
import Network
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import FilterPlatform
import PolicyWire

/// BUG-PLAT-03: Network reports the IPv4-mapped peer of a dual-stack IPv6 socket as IPv4 and keeps the scope of a link-local
/// peer (`fe80::1%lo0`). Both shapes used to get no envelope and were allowed without asking the policy.
final class DualStackAndScopedFlowPolicyTests: XCTestCase {
    private func flow(_ token: Data, _ host: NWEndpoint.Host, family: Int32) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            socketFamily: family, socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP,
            remote: CapturedFlow.endpoint(.hostPort(host: host, port: 443), socketFamily: family),
            observedAt: testObservedAt)
    }
    private func address(_ flow: CapturedFlow) -> String? { XPCDecisionBridge.envelope(flow)?.remoteAddress }

    func testIPv4PeerOfADualStackSocketReachesThePolicyAsIPv4() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let reported = NWEndpoint.Host("::ffff:192.0.2.7")
        guard case .ipv4 = reported else { return XCTFail("Network no longer reports a mapped peer as IPv4: \(reported)") }
        XCTAssertEqual(address(flow(token, reported, family: AF_INET6)), "192.0.2.7")
        XCTAssertEqual(address(flow(token, .ipv6(try XCTUnwrap(IPv6Address("::ffff:192.0.2.7"))), family: AF_INET6)), "192.0.2.7")
        XCTAssertEqual(address(flow(token, .ipv4(try XCTUnwrap(IPv4Address("192.0.2.7"))), family: AF_INET)), "192.0.2.7")
    }

    func testScopedLinkLocalPeerReachesThePolicyWithoutItsScope() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let reported = NWEndpoint.Host("fe80::1%lo0")
        XCTAssertEqual(String(describing: reported), "fe80::1%lo0")
        XCTAssertEqual(address(flow(token, reported, family: AF_INET6)), "fe80::1")
        XCTAssertEqual(address(flow(token, .ipv6(try XCTUnwrap(IPv6Address("2001:db8::1"))), family: AF_INET6)), "2001:db8::1")
    }

    func testPeerOfTheOtherFamilyIsStillRefused() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        XCTAssertNil(address(flow(token, .ipv6(try XCTUnwrap(IPv6Address("2001:db8::1"))), family: AF_INET)))
        XCTAssertNil(address(flow(token, .ipv6(try XCTUnwrap(IPv6Address("::ffff:192.0.2.7"))), family: AF_INET)))
        XCTAssertNil(address(flow(token, "host.example", family: AF_INET6)))
    }

    func testPolicyDecidesDualStackAndScopedFlows() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let rules = [
            Rule(id: "deny-v4", action: .deny, destination: Destination(.cidr, "192.0.2.0/24")),
            Rule(id: "deny-link-local", action: .deny, destination: Destination(.cidr, "fe80::/10"))
        ]
        let coordinator = try PolicyCoordinator(policy: Policy(rules: rules, mode: .silentAllow))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator)
        listener.activate()
        defer { listener.invalidate() }
        let bridge = try XPCDecisionBridge(endpoint: listener.listener.endpoint, daemonPin: pin, handshakeDuration: 1, udpDuration: 1, tcpDuration: 1)
        defer { bridge.stop() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.start { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
        for input in [flow(token, NWEndpoint.Host("::ffff:192.0.2.7"), family: AF_INET6), flow(token, NWEndpoint.Host("fe80::1%lo0"), family: AF_INET6)] {
            let verdict = await withCheckedContinuation { continuation in bridge.decide(input) { continuation.resume(returning: $0) } }
            XCTAssertEqual(verdict, .deny, "\(input.remote?.host ?? "-") was not decided by the policy")
        }
    }
}
