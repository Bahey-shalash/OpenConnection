import Clocks
import Darwin
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import FilterPlatform

/// The bridge's "no decision" cases against a scripted service (DIP-PLAT-03, X32, X36, X37): each ends in allow today, and only an
/// open alert nobody answered ends in deny. The two decision tables are here as parameterised tests, one named case per row: the
/// flows whose facts cannot become an envelope (F05) and the replies the bridge cannot use (F07).
extension XPCDecisionBridgeIntegrationTests {
    private func bridge(
        _ endpoint: NSXPCListenerEndpoint, handshake: TimeInterval = 1, poll: TimeInterval = 0.02, udp: TimeInterval = 1, tcp: TimeInterval = 1,
        clock: any WallClock = ManualClock()
    ) throws -> XPCDecisionBridge {
        try XPCDecisionBridge(
            endpoint: endpoint, daemonPin: pin, handshakeDuration: handshake, pollInterval: poll, udpDuration: udp, tcpDuration: tcp, clock: clock)
    }
    private func flow(
        id: UUID = UUID(), transport: CapturedFlow.Transport = .tcp, family: Int32 = AF_INET, type: Int32 = SOCK_STREAM,
        proto: Int32 = IPPROTO_TCP, host: String = "192.0.2.7", direction: CapturedFlow.Direction = .outgoing, app: Data? = nil,
        process: Data? = nil, hostname: String? = nil
    ) -> CapturedFlow {
        CapturedFlow(
            id: id, sourceAppAuditToken: app ?? token, sourceProcessAuditToken: process ?? token, direction: direction, transport: transport,
            socketFamily: family, socketType: type, socketProtocol: proto, remote: CapturedEndpoint(host: host, port: 443), assertedHostname: hostname,
            observedAt: testObservedAt)
    }

    // MARK: F05: a flow without an envelope

    /// A flow whose facts cannot become an envelope.
    enum NoEnvelopeFlow: Sendable, CustomTestStringConvertible {
        case appTokenTooShort, processTokenTooShort, remoteHostIsAName, remoteHostOfTheOtherFamily, directionUnknown, tcpOverADatagramSocket
        case tcpWithTheUDPProtocolNumber, udpOverAStreamSocket, icmpWithTheTCPProtocolNumber, socketFamilyNeitherIPv4NorIPv6

        var testDescription: String {
            switch self {
            case .appTokenTooShort: "app token too short"
            case .processTokenTooShort: "process token too short"
            case .remoteHostIsAName: "remote host is a name"
            case .remoteHostOfTheOtherFamily: "remote host of the other family"
            case .directionUnknown: "direction unknown"
            case .tcpOverADatagramSocket: "tcp over a datagram socket"
            case .tcpWithTheUDPProtocolNumber: "tcp with the udp protocol number"
            case .udpOverAStreamSocket: "udp over a stream socket"
            case .icmpWithTheTCPProtocolNumber: "icmp with the tcp protocol number"
            case .socketFamilyNeitherIPv4NorIPv6: "socket family neither IPv4 nor IPv6"
            }
        }
    }
    func flow(for row: NoEnvelopeFlow) -> CapturedFlow {
        switch row {
        case .appTokenTooShort: flow(app: Data([1, 2, 3]))
        case .processTokenTooShort: flow(process: Data([1, 2, 3]))
        case .remoteHostIsAName: flow(host: "host.example")
        case .remoteHostOfTheOtherFamily: flow(family: AF_INET6)
        case .directionUnknown: flow(direction: .unknown)
        case .tcpOverADatagramSocket: flow(type: SOCK_DGRAM)
        case .tcpWithTheUDPProtocolNumber: flow(proto: IPPROTO_UDP)
        case .udpOverAStreamSocket: flow(transport: .udp, type: SOCK_STREAM, proto: IPPROTO_UDP)
        case .icmpWithTheTCPProtocolNumber: flow(transport: .icmp, type: SOCK_DGRAM, proto: IPPROTO_TCP)
        case .socketFamilyNeitherIPv4NorIPv6: flow(family: AF_UNIX)
        }
    }

    /// A started bridge to a listener whose policy denies everything, so an allow can only come from the bridge itself.
    struct DenyAllRig {
        let listener: AuthenticatedProviderListener
        let bridge: XPCDecisionBridge
        func stop() {
            bridge.stop()
            listener.invalidate()
        }
    }
    func denyAllRig() async throws -> DenyAllRig {
        let denyAll = try PolicyCoordinator(policy: Policy(rules: [Rule(id: "deny-all", action: .deny)]))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: denyAll)
        listener.activate()
        let bridge = try bridge(listener.listener.endpoint)
        try await start(bridge)
        return DenyAllRig(listener: listener, bridge: bridge)
    }

    /// Pins invariants.md F05: every flow whose facts cannot become an envelope completes allow, and a valid flow does not.
    @Test(
        "a flow whose facts cannot become an envelope is allowed",
        arguments: [
            NoEnvelopeFlow.appTokenTooShort, .processTokenTooShort, .remoteHostIsAName, .remoteHostOfTheOtherFamily, .directionUnknown,
            .tcpOverADatagramSocket, .tcpWithTheUDPProtocolNumber, .udpOverAStreamSocket, .icmpWithTheTCPProtocolNumber,
            .socketFamilyNeitherIPv4NorIPv6
        ])
    func flowWithoutAnEnvelopeIsAllowed(row: NoEnvelopeFlow) async throws {
        let rig = try await denyAllRig()
        defer { rig.stop() }
        let decided = await decide(rig.bridge, flow())
        #expect(decided == .deny, "control: a valid flow is decided by the policy")
        let input = flow(for: row)
        #expect(XPCDecisionBridge.envelope(input) == nil, "\(row)")
        let verdict = await decide(rig.bridge, input)
        #expect(verdict == .allow, "\(row)")
    }

    /// F06: the longest accepted hostname (253 bytes) still builds an envelope and is decided by the policy.
    @Test("the longest accepted hostname still builds an envelope and is decided by the policy")
    func longestAcceptedHostnameIsDecidedByThePolicy() async throws {
        let rig = try await denyAllRig()
        defer { rig.stop() }
        let longest = flow(hostname: String(repeating: "a", count: 253))
        #expect(XPCDecisionBridge.envelope(longest) != nil)
        let longestVerdict = await decide(rig.bridge, longest)
        #expect(longestVerdict == .deny)
    }

    /// F05: the program chooses the name of its flow, so no name may keep the flow from the policy.
    @Test(
        "a flow is judged whatever name its program gave it",
        arguments: [String(repeating: "a", count: 254), String(repeating: "é", count: 40_000), "", ".", "\u{0}\n\u{202E}\"\\{}", "a b..c"])
    func aFlowIsJudgedWhateverItsName(name: String) async throws {
        let refusing = try await denyAllRig()
        defer { refusing.stop() }
        #expect(await decide(refusing.bridge, flow(hostname: name)) == .deny)
        let allowing = try fixture(policy: Policy(rules: [Rule(id: "allow", action: .allow, destination: Destination(.ip, "192.0.2.7"))], mode: .silentDeny))
        defer {
            allowing.bridge.stop()
            allowing.listener.invalidate()
        }
        try await start(allowing.bridge)
        #expect(await decide(allowing.bridge, flow(hostname: name)) == .allow, "the address still says where it goes")
    }
    @Test("a name that no host can have matches no rule for a site")
    func anOverlongNameMatchesNoRuleForASite() async throws {
        let site = Rule(id: "site", action: .allow, destination: Destination(.domain, "site.example"))
        let refusing = try fixture(policy: Policy(rules: [site], mode: .silentDeny))
        defer {
            refusing.bridge.stop()
            refusing.listener.invalidate()
        }
        try await start(refusing.bridge)
        #expect(await decide(refusing.bridge, flow(hostname: String(repeating: "a.", count: 150) + "site.example")) == .deny)
    }

    // MARK: F07: a reply the bridge cannot use

    /// A reply the bridge cannot use.
    enum UnusableReply: Sendable, CustomTestStringConvertible {
        case noDataAndNoError, anErrorString, anErrorStringBesideData, moreThan65536Bytes, notJSON, decidedWithoutADecision
        case pendingWithADecision, aDecisionForAnotherFlow, theActionAsk, aStateNobodyDefined

        var testDescription: String {
            switch self {
            case .noDataAndNoError: "no data and no error"
            case .anErrorString: "an error string"
            case .anErrorStringBesideData: "an error string beside data"
            case .moreThan65536Bytes: "more than 65,536 bytes"
            case .notJSON: "not JSON"
            case .decidedWithoutADecision: "decided without a decision"
            case .pendingWithADecision: "pending with a decision"
            case .aDecisionForAnotherFlow: "a decision for another flow"
            case .theActionAsk: "the action ask"
            case .aStateNobodyDefined: "a state nobody defined"
            }
        }
        /// What the scripted service answers to `evaluate` for the flow `id`.
        func answer(for id: UUID) throws -> ScriptedProviderService.Answer {
            switch self {
            case .noDataAndNoError: .reply(nil, nil)
            case .anErrorString: .reply(nil, "service failed")
            case .anErrorStringBesideData: .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: id, action: "deny"), "failed")
            case .moreThan65536Bytes: .reply(Data(repeating: 0x20, count: 65_537), nil)
            case .notJSON: .reply(Data("nonsense".utf8), nil)
            case .decidedWithoutADecision: .reply(try ScriptedProviderService.evaluation(state: "decided"), nil)
            case .pendingWithADecision: .reply(try ScriptedProviderService.evaluation(state: "pending", flowID: id, action: "deny"), nil)
            case .aDecisionForAnotherFlow: .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: UUID(), action: "deny"), nil)
            case .theActionAsk: .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: id, action: "ask"), nil)
            case .aStateNobodyDefined: .reply(Data(#"{"state":"maybe"}"#.utf8), nil)
            }
        }
    }

    /// Pins invariants.md F07 and X32: a missing, failed, oversized, undecodable or malformed reply is allowed.
    @Test(
        "an unusable reply is allowed",
        arguments: [
            UnusableReply.noDataAndNoError, .anErrorString, .anErrorStringBesideData, .moreThan65536Bytes, .notJSON, .decidedWithoutADecision,
            .pendingWithADecision, .aDecisionForAnotherFlow, .theActionAsk, .aStateNobodyDefined
        ])
    func unusableReplyIsAllowed(row: UnusableReply) async throws {
        let id = UUID()
        let service = ScriptedProviderService()
        let bridge = try bridge(service.endpoint)
        defer { bridge.stop() }
        try await start(bridge)
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: id, action: "deny"), nil)
        let control = await decide(bridge, flow(id: id))
        #expect(control == .deny, "control: a well-formed deny is honoured")
        service.evaluate = try row.answer(for: id)
        let verdict = await decide(bridge, flow(id: id))
        #expect(verdict == .allow, "\(row)")
    }

    // MARK: F08: a silent service

    /// A transport and the deadline its flows get.
    struct SilentTransport: Sendable, CustomTestStringConvertible {
        let transport: CapturedFlow.Transport
        let type: Int32
        let proto: Int32
        let deadline: TimeInterval
        var testDescription: String { "\(transport)" }
    }

    /// Pins invariants.md F08 and X37: a service that never answers `evaluate` is allowed when the deadline passes, for TCP and UDP.
    @Test(
        "a silent service is allowed at the deadline of the transport",
        arguments: [
            SilentTransport(transport: .udp, type: SOCK_DGRAM, proto: IPPROTO_UDP, deadline: 0.3),
            SilentTransport(transport: .tcp, type: SOCK_STREAM, proto: IPPROTO_TCP, deadline: 0.6)
        ])
    func silentServiceIsAllowedAtTheDeadline(row: SilentTransport) async throws {
        let service = ScriptedProviderService()
        let clock = ManualClock()
        let bridge = try bridge(service.endpoint, udp: 0.3, tcp: 0.6, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let decided = Task { await self.decide(bridge, self.flow(transport: row.transport, type: row.type, proto: row.proto)) }
        await clock.waitForSleepers(1)
        clock.advance(by: row.deadline * 0.8)
        #expect(clock.sleeperCount == 1, "\(row.transport) waits for its own deadline")
        clock.advance(by: row.deadline * 0.2 + 0.01)
        let verdict = await decided.value
        #expect(verdict == .allow, "\(row.transport)")
    }

    /// Pins invariants.md K33 (BUG-PLAT-05), bridge half: the cases the bridge decides at once complete before `decide` returns,
    /// so the provider can return their verdict from `handleNewFlow` instead of resuming the flow later.
    @Test("decisions made at once complete before decide returns")
    func decisionsMadeAtOnceCompleteBeforeDecideReturns() async throws {
        let service = ScriptedProviderService()
        let bridge = try bridge(service.endpoint)
        defer { bridge.stop() }
        try await start(bridge)
        let malformed = VerdictBox<BridgeVerdict>()
        bridge.decide(flow(family: AF_INET6)) { malformed.value = $0.verdict }
        #expect(malformed.value == .allow, "a flow without an envelope is answered within decide")
    }

    /// Pins invariants.md K09 (the count-and-log half) and F05: a flow allowed because no envelope could be built is counted, and
    /// logged in the filter category at the 1st, 2nd, 4th, ... such flow with the socket facts; a valid flow is not counted.
    @Test("a flow without an envelope is counted and logged")
    func aFlowWithoutAnEnvelopeIsCountedAndLogged() async throws {
        let service = ScriptedProviderService()
        let bridge = try bridge(service.endpoint)
        defer { bridge.stop() }
        try await start(bridge)
        let lines = LogLines()
        ServiceLog.shared.setSink { category, level, message, detail in
            if category == .filter, message.contains("no envelope") { lines.add("\(level.rawValue): \(message) [\(detail ?? "")]") }
        }
        defer { ServiceLog.shared.setSink(nil) }
        for _ in 0..<5 { _ = await decide(bridge, flow(family: AF_INET6)) }
        #expect(bridge.unbuildableEnvelopeCount == 5)
        let logged = lines.all
        #expect(logged.count == 3, "logged at the 1st, 2nd and 4th: \(logged)")
        #expect(logged.allSatisfy { $0.hasPrefix("error: flow allowed without a policy decision") }, "\(logged)")
        #expect(logged.last?.contains("4 so far; family \(AF_INET6), tcp") ?? false, "\(logged)")
        #expect(logged.last?.contains("remote 192.0.2.7") ?? false, "the address goes in the private detail")
        service.evaluate = .reply(nil, "refused")
        _ = await decide(bridge, flow(id: UUID(), host: "192.0.2.8"))
        #expect(bridge.unbuildableEnvelopeCount == 5, "a flow with an envelope is not counted")
    }

    /// Pins invariants.md F04: with 256 requests pending the next one is allowed without asking the service.
    @Test("the 257th pending request is allowed without an RPC")
    func the257thPendingRequestIsAllowedWithoutAnRPC() async throws {
        let service = ScriptedProviderService()
        let bridge = try bridge(service.endpoint, udp: 5, tcp: 5)
        defer { bridge.stop() }
        try await start(bridge)
        let held = HeldVerdictList()
        for _ in 0..<256 { bridge.decide(flow()) { held.add($0.verdict) } }
        let extra = await decide(bridge, flow())
        #expect(extra == .allow)
        #expect(held.count == 0, "the first 256 are still waiting for the service")
    }

    /// Pins invariants.md F13: the deadline of an open alert is the TCP duration for TCP and the UDP duration for the rest.
    @Test("an unanswered alert is denied at the duration of its transport")
    func anUnansweredAlertIsDeniedAtTheDurationOfItsTransport() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator)
        listener.activate()
        defer { listener.invalidate() }
        let clock = ManualClock()
        let bridge = try bridge(listener.listener.endpoint, udp: 0.2, tcp: 1.5, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let tcpDone = CompletionFlag()
        let tcpResult = VerdictBox<BridgeVerdict>()
        bridge.decide(flow(app: token, process: token)) {
            tcpResult.value = $0.verdict
            tcpDone.set()
        }
        let udpDecision = Task { await self.decide(bridge, self.flow(transport: .udp, type: SOCK_DGRAM, proto: IPPROTO_UDP)) }
        // The service has answered both flows as pending, which is what lets a deadline deny.
        await until("both questions are open") { bridge.openQuestionCount == 2 }
        clock.advance(by: 0.2)
        let udp = await udpDecision.value
        #expect(udp == .deny, "the UDP alert is denied at the UDP duration")
        #expect(!tcpDone.isSet, "the TCP alert is still open when the UDP one is denied")
        clock.advance(by: 1.3)
        await until("the TCP alert is denied") { tcpDone.isSet }
        #expect(tcpResult.value == .deny, "the TCP alert is denied at the TCP duration")
    }

    /// Pins invariants.md X32: a handshake answered false, or not answered in time, stops the bridge with no flow decided.
    @Test("a handshake that is refused or silent stops the bridge")
    func handshakeThatIsRefusedOrSilentStopsTheBridge() async throws {
        let refusing = ScriptedProviderService(ready: false)
        let refused = try bridge(refusing.endpoint)
        await #expect(throws: XPCBridgeError.handshakeRejected, "a refused handshake must fail the start") { try await start(refused) }
        let silent = ScriptedProviderService(ready: nil)
        let clock = ManualClock()
        let silentBridge = try bridge(silent.endpoint, handshake: 0.3, clock: clock)
        let starting = Task { try await self.start(silentBridge) }
        await clock.waitForSleepers(1)
        clock.advance(by: 0.3)
        await #expect(throws: XPCBridgeError.notReady, "a silent handshake must fail the start") { try await starting.value }
    }

    /// Pins invariants.md X32: `retire` follows the acknowledgement of the closing report at once.
    @Test("retire follows the acknowledgement of the closing report")
    func retireFollowsTheAcknowledgementOfTheClosingReport() async throws {
        let service = ScriptedProviderService()
        let id = UUID()
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: id, action: "allow"), nil)
        service.reportAck = true
        let bridge = try bridge(service.endpoint)
        defer { bridge.stop() }
        try await start(bridge)
        let verdict = await decide(bridge, flow(id: id))
        #expect(verdict == .allow)
        bridge.report(flowID: id, disposition: .allow, sent: 1, received: 2, closed: true, observedAt: testObservedAt)
        await until("the flow is retired") { !service.retired.isEmpty }
        #expect(service.retired == [id.uuidString])
        #expect(service.reports.count == 1)
    }

    /// Pins invariants.md X32: when the closing report is never acknowledged, `retire` is sent 2 seconds after it.
    @Test("retire is sent two seconds after an unacknowledged closing report")
    func retireIsSentTwoSecondsAfterAnUnacknowledgedClosingReport() async throws {
        let service = ScriptedProviderService()
        let id = UUID()
        service.evaluate = .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: id, action: "allow"), nil)
        service.reportAck = nil
        let clock = ManualClock()
        let bridge = try bridge(service.endpoint, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        _ = await decide(bridge, flow(id: id))
        bridge.report(flowID: id, disposition: .allow, sent: 1, received: 2, closed: true, observedAt: testObservedAt)
        _ = bridge.unbuildableEnvelopeCount  // a read on the bridge queue, so the report above has set its timer
        await clock.waitForSleepers(1)
        clock.advance(by: 1.5)
        #expect(service.retired.isEmpty, "not before the 2 second timer")
        #expect(clock.sleeperCount == 1)
        clock.advance(by: 0.5)
        await until("the flow is retired") { !service.retired.isEmpty }
        #expect(service.retired == [id.uuidString])
    }
}

private final class CompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
private final class VerdictBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
private final class HeldVerdictList: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [BridgeVerdict] = []
    func add(_ verdict: BridgeVerdict) { lock.withLock { all.append(verdict) } }
    var count: Int { lock.withLock { all.count } }
}

private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
