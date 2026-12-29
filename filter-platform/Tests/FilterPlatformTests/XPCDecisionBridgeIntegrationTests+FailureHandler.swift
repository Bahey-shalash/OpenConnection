import Darwin
import Foundation
import Network
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import FilterPlatform

/// A bridge that fails in the window before the provider's failure handler is set, and the flows the policy decides although Network
/// reports their peer in an unusual shape.
extension XPCDecisionBridgeIntegrationTests {
    // MARK: BUG-PLAT-02

    /// The provider sets the failure handler one queue hop after the bridge reports it started. A bridge that fails in that window
    /// must still reach the handler, or the provider keeps a dead bridge and lets every flow through until restart.
    func runningBridge() async throws -> (XPCDecisionBridge, AuthenticatedProviderListener) {
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])))
        listener.activate()
        let bridge = try XPCDecisionBridge(endpoint: listener.listener.endpoint, daemonPin: pin, handshakeDuration: 1, udpDuration: 1, tcpDuration: 1)
        try await start(bridge)
        return (bridge, listener)
    }

    @Test("a failure before the handler is set is reported when the handler is set")
    func failureBeforeTheHandlerIsSetIsReportedWhenTheHandlerIsSet() async throws {
        let (bridge, listener) = try await runningBridge()
        defer { listener.invalidate() }
        bridge.stop()  // Runs on the bridge queue before the handler below is stored.
        let reported = Occurrence()
        bridge.setFailureHandler { _ in reported.fulfill() }
        await reported.wait(timeout: .seconds(1), "failure reaches a handler set after it")
        let again = LockedBox(0)
        bridge.setFailureHandler { _ in again.value += 1 }
        _ = bridge.unbuildableEnvelopeCount  // a read on the bridge queue: the handler above has been handled by now
        #expect(again.value == 0, "the failure is reported once")
    }

    @Test("a service loss before the handler is set still reaches the handler")
    func serviceLossBeforeTheHandlerIsSetStillReachesTheHandler() async throws {
        let (bridge, listener) = try await runningBridge()
        listener.invalidate()
        // The decision completes only once the bridge has seen the lost connection, so the failure precedes the handler.
        let flow = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            socketFamily: AF_INET, socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP,
            remote: CapturedEndpoint(host: "192.0.2.7", port: 443), observedAt: testObservedAt)
        let verdict = await withCheckedContinuation { continuation in bridge.decide(flow) { continuation.resume(returning: $0.verdict) } }
        #expect(verdict == XPCDecisionBridge.serviceUnavailableVerdict)
        let reported = Occurrence()
        bridge.setFailureHandler { error in
            if case XPCBridgeError.transportFailure? = error as? XPCBridgeError { reported.fulfill() }
        }
        await reported.wait(timeout: .seconds(2), "service loss reaches a handler set after it")
    }

    // MARK: BUG-PLAT-03

    private func peerFlow(_ token: Data, _ host: NWEndpoint.Host, family: Int32) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            socketFamily: family, socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP,
            remote: CapturedFlow.endpoint(.hostPort(host: host, port: 443), socketFamily: family),
            observedAt: testObservedAt)
    }

    @Test("the policy decides dual-stack and scoped flows")
    func policyDecidesDualStackAndScopedFlows() async throws {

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
        for input in [peerFlow(token, NWEndpoint.Host("::ffff:192.0.2.7"), family: AF_INET6), peerFlow(token, NWEndpoint.Host("fe80::1%lo0"), family: AF_INET6)]
        {
            let verdict = await withCheckedContinuation { continuation in bridge.decide(input) { continuation.resume(returning: $0.verdict) } }
            #expect(verdict == .deny, "\(input.remote?.host ?? "-") was not decided by the policy")
        }
    }
}
