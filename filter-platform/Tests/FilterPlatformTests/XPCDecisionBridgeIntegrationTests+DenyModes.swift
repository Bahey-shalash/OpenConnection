import Clocks
import Darwin
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import FilterPlatform

/// The bridge in the deny modes of the fail-mode setting (DIP-PLAT-03, owner decision 1): the counterparts of the tables of
/// `XPCDecisionBridgeIntegrationTests+FailOpen`, which stay the default mode's tests, and the way the bridge learns the mode.
extension XPCDecisionBridgeIntegrationTests {
    private func state(_ mode: FilterFailMode) -> FailModeState {
        let state = FailModeState()
        state.learn(mode)
        return state
    }
    private func modeBridge(
        _ endpoint: NSXPCListenerEndpoint, _ state: FailModeState, udp: TimeInterval = 1, tcp: TimeInterval = 1, interval: TimeInterval = 5,
        clock: any WallClock = SystemClock()
    ) throws -> XPCDecisionBridge {
        try XPCDecisionBridge(
            endpoint: endpoint, daemonPin: pin, handshakeDuration: 1, pollInterval: 0.02, udpDuration: udp, tcpDuration: tcp, clock: clock,
            failMode: state, availabilityInterval: interval)
    }
    private func modeFlow(id: UUID = UUID(), transport: CapturedFlow.Transport = .tcp, family: Int32 = AF_INET) -> CapturedFlow {
        let udp = transport == .udp
        return CapturedFlow(
            id: id, sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: transport, socketFamily: family,
            socketType: udp ? SOCK_DGRAM : SOCK_STREAM, socketProtocol: udp ? IPPROTO_UDP : IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443),
            observedAt: testObservedAt)
    }
    private func reply(_ mode: FilterFailMode) throws -> ScriptedProviderService.Answer {
        .reply(try WireCoding.encoder.encode(FilterAvailabilityReply(failMode: mode)), nil)
    }

    /// Pins invariants.md F05 and K09 in the deny modes: a flow without an envelope is denied in denyAll and still allowed in
    /// denyOnOverload, and it is counted and logged either way.
    @Test(
        "a flow without an envelope follows the deny mode and is counted and logged",
        arguments: [(FilterFailMode.denyOnOverload, BridgeVerdict.allow), (.denyAll, .deny)])
    func flowWithoutAnEnvelopeFollowsTheMode(mode: FilterFailMode, expected: BridgeVerdict) async throws {
        let service = ScriptedProviderService()
        let bridge = try modeBridge(service.endpoint, state(mode))
        defer { bridge.stop() }
        try await start(bridge)
        let lines = LogLines()
        ServiceLog.shared.setSink { category, level, message, _ in
            if category == .filter, message.contains("no envelope") { lines.add("\(level.rawValue): \(message)") }
        }
        defer { ServiceLog.shared.setSink(nil) }
        let unbuildable = await decide(bridge, modeFlow(family: AF_INET6))
        ServiceLog.shared.setSink(nil)
        #expect(unbuildable == expected, "a flow without an envelope in \(mode.rawValue)")
        #expect(bridge.unbuildableEnvelopeCount == 1)
        #expect(
            lines.all.first?.hasPrefix("error: flow \(expected == .allow ? "allowed" : "denied") without a policy decision: no envelope") == true,
            "\(lines.all)")
    }

    /// A reply the bridge cannot use, which the deny modes treat as no decision (F07).
    enum DenyModeReply: Sendable, CustomTestStringConvertible {
        case anErrorString, noDataAndNoError, notJSON, aDecisionForAnotherFlowThatAllows

        var testDescription: String {
            switch self {
            case .anErrorString: "an error string"
            case .noDataAndNoError: "no data and no error"
            case .notJSON: "not JSON"
            case .aDecisionForAnotherFlowThatAllows: "a decision for another flow"
            }
        }
        func answer() throws -> ScriptedProviderService.Answer {
            switch self {
            case .anErrorString: .reply(nil, "service failed")
            case .noDataAndNoError: .reply(nil, nil)
            case .notJSON: .reply(Data("nonsense".utf8), nil)
            case .aDecisionForAnotherFlowThatAllows: .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: UUID(), action: "allow"), nil)
            }
        }
    }

    /// Pins invariants.md F07 in the deny modes: every unusable reply is denied in denyAll and still allowed in denyOnOverload.
    @Test(
        "an unusable reply follows the deny mode",
        arguments: [DenyModeReply.anErrorString, .noDataAndNoError, .notJSON, .aDecisionForAnotherFlowThatAllows],
        [FilterFailMode.denyOnOverload, .denyAll])
    func unusableReplyFollowsTheMode(reply: DenyModeReply, mode: FilterFailMode) async throws {
        let expected: BridgeVerdict = mode == .denyAll ? .deny : .allow
        let service = ScriptedProviderService()
        let bridge = try modeBridge(service.endpoint, state(mode))
        defer { bridge.stop() }
        try await start(bridge)
        service.evaluate = try reply.answer()
        let verdict = await decide(bridge, modeFlow(id: UUID()))
        #expect(verdict == expected, "\(reply) in \(mode.rawValue)")
    }

    /// Pins invariants.md F08 in denyAll: a service that never answers is denied at the deadline.
    @Test("a silent service is denied at the deadline in denyAll")
    func aSilentServiceIsDeniedAtTheDeadlineInDenyAll() async throws {
        let service = ScriptedProviderService()
        let clock = ManualClock()
        let bridge = try modeBridge(service.endpoint, state(.denyAll), udp: 0.3, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let decided = Task { await self.decide(bridge, self.modeFlow(transport: .udp)) }
        await clock.waitForSleepers(1)
        clock.advance(by: 0.31)
        let verdict = await decided.value
        #expect(verdict == .deny)
    }

    /// Pins invariants.md F04 in the deny modes: the 257th request is denied without an RPC in both, and stopping the bridge denies
    /// the held requests only in denyAll.
    @Test(
        "the 257th pending request is denied in both deny modes, and a stop denies the held ones only in denyAll",
        arguments: [(FilterFailMode.denyOnOverload, BridgeVerdict.allow), (.denyAll, .deny)])
    func the257thPendingRequestIsDeniedInBothDenyModes(mode: FilterFailMode, held: BridgeVerdict) async throws {
        let service = ScriptedProviderService()
        let modeState = state(mode)
        let bridge = try modeBridge(service.endpoint, modeState, udp: 5, tcp: 5)
        try await start(bridge)
        let list = Verdicts()
        for _ in 0..<256 { bridge.decide(modeFlow()) { list.add($0.verdict) } }
        let extra = await decide(bridge, modeFlow())
        #expect(extra == .deny, "the 257th in \(mode.rawValue)")
        #expect(modeState.counts.overloaded == 1)
        bridge.stop()
        await until("every held request is answered") { list.count == 256 }
        #expect(list.all == Array(repeating: held, count: 256), "stopping the bridge in \(mode.rawValue)")
    }

    /// Pins invariants.md K33 and X32 in denyAll: a bridge that is not running, or whose handshake was refused, denies within `decide`.
    @Test("a bridge that is not running denies in denyAll")
    func bridgeThatIsNotRunningDeniesInDenyAll() async throws {
        let service = ScriptedProviderService()
        let notStarted = try modeBridge(service.endpoint, state(.denyAll))
        let early = Verdicts()
        notStarted.decide(modeFlow()) { early.add($0.verdict) }
        #expect(early.all == [.deny], "answered within decide")
        notStarted.stop()
        let refusing = ScriptedProviderService(ready: false)
        let refused = try modeBridge(refusing.endpoint, state(.denyAll))
        await #expect(throws: XPCBridgeError.handshakeRejected, "a refused handshake must fail the start") { try await start(refused) }
        let verdict = await decide(refused, modeFlow())
        #expect(verdict == .deny)
    }

    /// The bridge learns the mode when it starts, asks again from `decide` once the interval has passed, sends its counts with each
    /// request, and keeps the mode and the counts when the service cannot answer.
    @Test("the bridge learns the mode and reports its counts")
    func theBridgeLearnsTheModeAndReportsItsCounts() async throws {
        let service = ScriptedProviderService()
        service.availability = try reply(.denyOnOverload)
        let clock = ManualClock()
        let modeState = FailModeState()
        let bridge = try modeBridge(service.endpoint, modeState, interval: 5, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        await until("the mode is learned at start") { modeState.current == FailMode(.denyOnOverload) }
        #expect(service.availabilityReports.count == 1)
        for _ in 0..<3 { _ = await decide(bridge, modeFlow(family: AF_INET6)) }
        #expect(service.availabilityReports.count == 1, "no request before the interval")
        service.availability = .reply(nil, "unavailable")
        clock.advance(by: 5)
        _ = await decide(bridge, modeFlow(family: AF_INET6))
        await until("the second request") { service.availabilityReports.count == 2 }
        let second = try WireCoding.decoder.decode(FilterAvailabilityReport.self, from: service.availabilityReports[1])
        #expect(second == FilterAvailabilityReport(withoutDecision: 3, overloaded: 0, denied: 0), "the counts since the last report")
        await until("the failed report's counts are back") { modeState.counts.withoutDecision == 4 }
        #expect(modeState.current == FailMode(.denyOnOverload), "a failed request keeps the mode")
        service.availability = try reply(.denyAll)
        clock.advance(by: 5)
        _ = await decide(bridge, modeFlow(family: AF_INET6))
        await until("the change is learned") { modeState.current == FailMode(.denyAll) }
        let third = try WireCoding.decoder.decode(FilterAvailabilityReport.self, from: service.availabilityReports[2])
        #expect(third.withoutDecision == 4)
        await until("the acknowledged counts are gone") { modeState.counts.withoutDecision == 1 }
    }

    /// The person switches Block Everything on or off while no connection opens, and the service may leave right after.
    @Test("the bridge learns a changed protection without a new connection, also right after its last request")
    func theBridgeLearnsAChangeWithoutAConnection() async throws {
        let service = ScriptedProviderService()
        service.availability = try reply(.allow)
        let clock = ManualClock()
        let modeState = FailModeState()
        let bridge = try modeBridge(service.endpoint, modeState, interval: 5, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        await until("the first request") { service.availabilityReports.count == 1 }
        service.availability = .reply(try WireCoding.encoder.encode(FilterAvailabilityReply(failMode: .allow, protection: .closed)), nil)
        try await service.end([])
        await until("the timers are set") { clock.sleeperCount >= 2 }
        #expect(service.availabilityReports.count == 1, "not twice within the interval")
        clock.advance(by: 5)
        await until("the change is learned") { modeState.current.protection == .closed }
        clock.advance(by: 5)
        service.availability = .reply(Data(#"{"failMode":"allow","protection":"later"}"#.utf8), nil)
        try await service.end([])
        await until("the next request") { service.availabilityReports.count == 3 }
        #expect(modeState.current == FailMode(.allow, protection: .closed), "an unknown protection keeps the one in force")
    }

    /// Pins the path from the service: the real provider listener serves the mode its host wires in, and `allow` without one.
    @Test(
        "the real service hands the filter its mode, and allow without a setting",
        arguments: [(FilterFailMode?.some(.denyAll), BridgeVerdict.deny), (nil, .allow)])
    func realServiceHandsTheFilterItsMode(wired: FilterFailMode?, expected: BridgeVerdict) async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        var source: (@Sendable () async -> FilterFailMode)?
        if let wired { source = { wired } }
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator, failMode: source)
        listener.activate()
        let modeState = FailModeState()
        let bridge = try modeBridge(listener.listener.endpoint, modeState)
        try await start(bridge)
        if let wired { await until("the mode reaches the filter") { modeState.current == FailMode(wired) } }
        let verdict = await decide(bridge, modeFlow(family: AF_INET6))
        #expect(verdict == expected, "a flow without an envelope with \(wired?.rawValue ?? "no setting")")
        bridge.stop()
        await listener.stop()
    }
}

private final class Verdicts: @unchecked Sendable {
    private let lock = NSLock()
    private var verdicts: [BridgeVerdict] = []
    func add(_ verdict: BridgeVerdict) { lock.withLock { verdicts.append(verdict) } }
    var count: Int { lock.withLock { verdicts.count } }
    var all: [BridgeVerdict] { lock.withLock { verdicts } }
}
private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
