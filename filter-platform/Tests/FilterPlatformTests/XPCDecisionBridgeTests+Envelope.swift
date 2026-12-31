import Darwin
import Foundation
import Network
import PolicyCore
import PolicyWire
import Testing

@testable import FilterPlatform

/// What a flow's facts become on the wire (K09, F05): a portless claim for ICMP, nothing for facts that do not hold together, and the
/// IPv4 or unscoped address of the peers Network reports in other shapes (BUG-PLAT-03).
extension XPCDecisionBridgeTests {
    @Test("an ICMP flow becomes a portless provider claim")
    func icmpFlowsBecomePortlessProviderClaims() throws {
        let icmp = try #require(XPCDecisionBridge.envelope(icmpFlow(token)))
        #expect(icmp.transport == .icmp)
        #expect(icmp.remotePort == nil)
        #expect(XPCDecisionBridge.envelope(icmpFlow(token, protocol: IPPROTO_TCP)) == nil, "a flow labelled ICMP must carry an ICMP protocol number")
        let other = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .other, socketFamily: AF_INET,
            socketType: SOCK_RAW, socketProtocol: 132, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
        #expect(try #require(XPCDecisionBridge.envelope(other)).transport == .other)
    }

    @Test("a flow that is neither TCP nor UDP says which protocol it uses", arguments: [(Int32(47), UInt8?(47)), (0, nil), (255, 255), (256, nil)])
    func aFlowSaysWhichProtocolItUses(number: Int32, sent: UInt8?) throws {
        let raw = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .other, socketFamily: AF_INET,
            socketType: SOCK_RAW, socketProtocol: number, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
        #expect(try #require(XPCDecisionBridge.envelope(raw)).protocolNumber == sent)
        #expect(try #require(XPCDecisionBridge.envelope(icmpFlow(token, protocol: IPPROTO_ICMPV6))).protocolNumber == 58)
        #expect(try #require(XPCDecisionBridge.envelope(flow(token))).protocolNumber == nil, "the transport says it all")
    }

    @Test("malformed OS facts never become provider claims")
    func malformedOSFactsNeverBecomeProviderClaims() async throws {
        #expect(XPCDecisionBridge.envelope(flow(token, direction: .unknown)) == nil)
        #expect(XPCDecisionBridge.envelope(flow(token, host: "host.example")) == nil)
        #expect(XPCDecisionBridge.envelope(flow(token, host: "192.0.2.7", family: AF_INET6)) == nil)
        #expect(XPCDecisionBridge.envelope(flow(Data([1, 2, 3]))) == nil)
        let missingProcess = CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: nil, direction: .outgoing, transport: .tcp, socketFamily: AF_INET,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443), observedAt: testObservedAt)
        #expect(XPCDecisionBridge.envelope(missingProcess) == nil)
        let valid = try #require(XPCDecisionBridge.envelope(flow(token)))
        #expect(valid.sourceAppAuditToken == token)
        #expect(valid.sourceProcessAuditToken == token)
        #expect(valid.assertedHostname == "asserted-only.example")
    }

    @Test("a name that no host can have is left out, the longest one is kept, with and without its final dot")
    func aNameNoHostCanHaveIsLeftOut() throws {
        let longest = String(repeating: "a", count: 253)
        let names: [(String, String?)] = [(longest, longest), (longest + ".", longest + "."), (longest + "a", nil), (longest + "a.", nil), ("", nil)]
        for (name, sent) in names {
            let named = CapturedFlow(
                id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp, socketFamily: AF_INET,
                socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443), assertedHostname: name,
                observedAt: testObservedAt)
            #expect(try #require(XPCDecisionBridge.envelope(named)).assertedHostname == sent)
        }
    }

    @Test("an incoming connection says which port of this Mac it arrived at, an outgoing one does not")
    func anIncomingConnectionSaysWhichPortItArrivedAt() throws {
        func port(_ direction: CapturedFlow.Direction) throws -> UInt16? {
            let flow = CapturedFlow(
                id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: direction, transport: .tcp, socketFamily: AF_INET,
                socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, local: CapturedEndpoint(host: "192.0.2.1", port: 22),
                remote: CapturedEndpoint(host: "192.0.2.7", port: 53_533), observedAt: testObservedAt)
            return try #require(XPCDecisionBridge.envelope(flow)).localPort
        }
        #expect(try port(.incoming) == 22)
        #expect(try port(.outgoing) == nil)
    }

    // MARK: peers in other shapes (BUG-PLAT-03)

    private func peerFlow(_ token: Data, _ host: NWEndpoint.Host, family: Int32) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .tcp,
            socketFamily: family, socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP,
            remote: CapturedFlow.endpoint(.hostPort(host: host, port: 443), socketFamily: family),
            observedAt: testObservedAt)
    }
    private func address(_ flow: CapturedFlow) -> String? { XPCDecisionBridge.envelope(flow)?.remoteAddress }

    @Test("an IPv4 peer of a dual-stack socket reaches the policy as IPv4")
    func ipv4PeerOfADualStackSocketReachesThePolicyAsIPv4() throws {
        let reported = NWEndpoint.Host("::ffff:192.0.2.7")
        guard case .ipv4 = reported else {
            Issue.record("Network no longer reports a mapped peer as IPv4: \(reported)")
            return
        }
        #expect(address(peerFlow(token, reported, family: AF_INET6)) == "192.0.2.7")
        #expect(address(peerFlow(token, .ipv6(try #require(IPv6Address("::ffff:192.0.2.7"))), family: AF_INET6)) == "192.0.2.7")
        #expect(address(peerFlow(token, .ipv4(try #require(IPv4Address("192.0.2.7"))), family: AF_INET)) == "192.0.2.7")
    }

    @Test("a scoped link-local peer reaches the policy without its scope")
    func scopedLinkLocalPeerReachesThePolicyWithoutItsScope() throws {
        let reported = NWEndpoint.Host("fe80::1%lo0")
        #expect(String(describing: reported) == "fe80::1%lo0")
        #expect(address(peerFlow(token, reported, family: AF_INET6)) == "fe80::1")
        #expect(address(peerFlow(token, .ipv6(try #require(IPv6Address("2001:db8::1"))), family: AF_INET6)) == "2001:db8::1")
    }

    @Test("a peer of the other family is still refused")
    func peerOfTheOtherFamilyIsStillRefused() throws {
        #expect(address(peerFlow(token, .ipv6(try #require(IPv6Address("2001:db8::1"))), family: AF_INET)) == nil)
        #expect(address(peerFlow(token, .ipv6(try #require(IPv6Address("::ffff:192.0.2.7"))), family: AF_INET)) == nil)
        #expect(address(peerFlow(token, "host.example", family: AF_INET6)) == nil)
    }
}
