import Darwin
import Foundation
import Network
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import FilterPlatform

/// The bridge's envelope, reply and limit rules, which need no service: what a flow becomes on the wire (SRP-PLAT-01, X32, X36). The
/// bridge against a real service listener, and its fail-mode tables, are in `XPCDecisionBridgeIntegrationTests`.
struct XPCDecisionBridgeTests {
    /// Any 32 bytes make an audit token for an envelope: building one reads nothing from the system.
    let token = Data(repeating: 7, count: 32)
    /// A pin no peer has, for a bridge that never connects.
    let pin: PeerCodePin

    init() throws { pin = try PeerCodePin.codeDirectoryHash(Data(repeating: 0x11, count: 20)) }

    func flow(
        _ token: Data, id: UUID = UUID(), direction: CapturedFlow.Direction = .outgoing, host: String = "192.0.2.7", family: Int32 = AF_INET,
        processToken: Data? = nil
    ) -> CapturedFlow {
        CapturedFlow(
            id: id, sourceAppAuditToken: token, sourceProcessAuditToken: processToken ?? token, direction: direction, transport: .tcp, socketFamily: family,
            socketType: SOCK_STREAM, socketProtocol: IPPROTO_TCP, remote: CapturedEndpoint(host: host, port: 443), assertedHostname: "asserted-only.example",
            observedAt: testObservedAt)
    }
    func icmpFlow(_ token: Data, protocol number: Int32 = IPPROTO_ICMP) -> CapturedFlow {
        CapturedFlow(
            id: UUID(), sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: .icmp, socketFamily: AF_INET,
            socketType: SOCK_DGRAM, socketProtocol: number, remote: CapturedEndpoint(host: "192.0.2.7", port: 0), observedAt: testObservedAt)
    }

    @Test("a decided reply must bind the flow and exclude ask")
    func decidedReplyMustBindFlowAndExcludeAsk() throws {
        let id = UUID()
        func data(_ flowID: UUID, action: String, state: String = "decided") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "state": state, "decision": ["flowID": flowID.uuidString, "action": action, "reason": "test", "hideFromMonitor": false]
            ])
        }
        #expect(throws: (any Error).self) { try XPCDecisionBridge.interpret(data(UUID(), action: "allow"), flowID: id) }
        #expect(throws: (any Error).self) { try XPCDecisionBridge.interpret(data(id, action: "ask"), flowID: id) }
        #expect(throws: (any Error).self) { try XPCDecisionBridge.interpret(data(id, action: "allow", state: "pending"), flowID: id) }
        guard case .decided(let result) = try XPCDecisionBridge.interpret(data(id, action: "allow"), flowID: id) else {
            Issue.record("failed")
            return
        }
        #expect(result == .allow)
    }

    /// The defaults are read from the bridge's own stored properties, with an endpoint nobody listens on: nothing is sent.
    /// Pins invariants.md X36 and X32: the defaults are 7 s (UDP), 29 s (TCP), 5 s (handshake) and 0.25 s (poll), and validation
    /// keeps UDP under 8 s and TCP under 30 s.
    @Test("the bridge deadlines default to their documented values and validation keeps UDP under 8 s and TCP under 30 s")
    func deadlinesHaveTheirDefaultsAndValidationKeepsThemUnderTheLimits() throws {
        let listener = NSXPCListener.anonymous()
        let defaults = try XPCDecisionBridge(endpoint: listener.endpoint, daemonPin: pin)
        let values = Dictionary(uniqueKeysWithValues: Mirror(reflecting: defaults).children.compactMap { child in child.label.map { ($0, child.value) } })
        #expect(values["udpDuration"] as? TimeInterval == 7)
        #expect(values["tcpDuration"] as? TimeInterval == 29)
        #expect(values["handshakeDuration"] as? TimeInterval == 5)
        #expect(values["pollInterval"] as? TimeInterval == 0.25)
        func accepts(udp: TimeInterval, tcp: TimeInterval) -> Bool {
            (try? XPCDecisionBridge(endpoint: listener.endpoint, daemonPin: pin, udpDuration: udp, tcpDuration: tcp)) != nil
        }
        #expect(accepts(udp: 7.99, tcp: 29.99))
        #expect(!accepts(udp: 8, tcp: 29))
        #expect(!accepts(udp: 7, tcp: 30))
        #expect(!accepts(udp: 0, tcp: 29))
        #expect(!accepts(udp: 7, tcp: .infinity))
        #expect((try? XPCDecisionBridge(serviceName: "bad name", daemonPin: pin)) == nil)
        #expect((try? XPCDecisionBridge(serviceName: "", daemonPin: pin)) == nil)
    }
}
