import XCTest
import Foundation
import Clocks
import Darwin
import NetworkExtension
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
@testable import FilterPlatform

/// The filter's one policy for flows without a decision (DIP-PLAT-03, owner decision 1): every situation in every mode, and the deny
/// modes' counterparts of the wave 2 fail-mode tables (`FilterDataProviderFailModeTests`, `XPCDecisionBridgeFailOpenTests`), which
/// stay the default mode's tests.
@available(macOS 15.4, *)
final class FailModeTests: XCTestCase {
    private var token = Data()
    private var pin: PeerCodePin?
    override func setUpWithError() throws {
        token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
    }

    // MARK: the table

    /// Pins invariants.md X37 and F01 to F13 (the mode half): the verdict of every situation in every mode, written out rather than
    /// derived, and a mode this build does not know is `allow`.
    func testEverySituationHasItsVerdictInEveryMode() {
        let a = BridgeVerdict.allow
        let d = BridgeVerdict.deny
        // situation: (allow, denyOnOverload, denyAll)
        let table: [NoDecision: (BridgeVerdict, BridgeVerdict, BridgeVerdict)] = [
            .notASocketFlow: (a, a, a), .providerStopped: (a, a, a), .noBridge: (a, a, d), .bridgeFailed: (a, a, d), .transportError: (a, a, d),
            .duplicateFlow: (a, a, d), .pendingFull: (a, d, d), .trackedFull: (a, d, d), .noEnvelope: (a, a, d), .encodeFailed: (a, a, d),
            .admissionRejected: (a, a, d), .malformedReply: (a, a, d), .silentService: (a, a, d)
        ]
        XCTAssertEqual(Set(table.keys), Set(NoDecision.allCases), "every situation has a row")
        for (situation, expected) in table {
            XCTAssertEqual(FailMode(.allow).verdict(for: situation), expected.0, "\(situation) in allow")
            XCTAssertEqual(FailMode(.denyOnOverload).verdict(for: situation), expected.1, "\(situation) in denyOnOverload")
            XCTAssertEqual(FailMode(.denyAll).verdict(for: situation), expected.2, "\(situation) in denyAll")
            XCTAssertEqual(FailMode(.unknown("fromANewerApp")).verdict(for: situation), .allow, "\(situation) in an unknown mode")
            XCTAssertEqual(situation.isOverload, situation == .pendingFull || situation == .trackedFull, "\(situation) overload")
        }
        XCTAssertEqual(FailMode.allowAlways, FailMode(.allow))
        XCTAssertEqual(XPCDecisionBridge.serviceUnavailableVerdict, .allow, "the default mode's verdict")
    }

    /// The shared state starts in `allow`, counts every flow without a decision, overload and denials on their own, and gives the
    /// counts back when a report is lost.
    func testTheStateCountsFlowsWithoutADecisionAndOverloadOnItsOwn() {
        let state = FailModeState()
        XCTAssertEqual(state.current, .allowAlways, "allow until a mode is learned")
        XCTAssertEqual(state.verdict(for: .pendingFull), .allow)
        XCTAssertEqual(state.verdict(for: .noBridge), .allow)
        state.learn(.denyAll)
        XCTAssertEqual(state.current, FailMode(.denyAll))
        XCTAssertEqual(state.verdict(for: .trackedFull), .deny)
        XCTAssertEqual(state.verdict(for: .notASocketFlow), .allow)
        XCTAssertEqual(state.counts, FilterAvailabilityReport(withoutDecision: 4, overloaded: 2, denied: 1))
        let report = state.takeReport()
        XCTAssertEqual(report, FilterAvailabilityReport(withoutDecision: 4, overloaded: 2, denied: 1))
        XCTAssertEqual(state.counts, FilterAvailabilityReport())
        _ = state.verdict(for: .silentService)
        state.restore(report)
        XCTAssertEqual(state.counts, FilterAvailabilityReport(withoutDecision: 5, overloaded: 2, denied: 2))
        state.learn(.unknown("later"))
        XCTAssertEqual(state.verdict(for: .pendingFull), .allow, "an unknown mode allows")
    }

    // MARK: the provider in the deny modes

    private func socketFlow(protocolNumber: Int32 = IPPROTO_TCP) -> StubSocketFlow { StubSocketFlow(token: token, protocolNumber: protocolNumber) }
    private func kind(_ verdict: NEFilterVerdict) -> String { VerdictKind.of(verdict)?.rawValue ?? "unknown" }
    private struct Outcome: Equatable {
        let returned: String
        let resumed: String?
    }
    private func withProvider(
        _ mode: FilterFailMode, _ bridges: [FakeDecisionBridge], started: Bool = true, clock: any WallClock = SystemClock(),
        _ body: (RecordingFilterProvider) async throws -> Outcome
    ) async throws -> Outcome {
        let provider = RecordingFilterProvider(bridges: bridges, clock: clock)
        provider.failMode.learn(mode)
        if started { try await provider.startAndWaitForBridge() }
        let outcome: Outcome
        do { outcome = try await body(provider) } catch {
            await provider.stopAndWait()
            throw error
        }
        await provider.stopAndWait()
        return outcome
    }
    private func outcome(_ provider: RecordingFilterProvider, _ flow: NEFilterFlow, then act: () -> Void = {}) -> Outcome {
        let returned = provider.handleNewFlow(flow)
        provider.settle()
        act()
        provider.settle()
        return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
    }

    /// Pins invariants.md F01, F02, F03, F09 and F10 in the deny modes: the rows of `FilterDataProviderFailModeTests` whose verdict
    /// the provider decides itself, with what each deny mode makes of them.
    func testTheProviderAppliesTheDenyModes() async throws {
        typealias Run = (FailModeTests, FilterFailMode) async throws -> Outcome
        let rows: [(id: String, situation: String, denyOnOverload: Outcome, denyAll: Outcome, run: Run)] = [
            (
                "F01", "no bridge connected", Outcome(returned: "allow", resumed: nil), Outcome(returned: "drop", resumed: nil),
                { test, mode in
                    try await test.withProvider(mode, [FakeDecisionBridge(startError: XPCBridgeError.notReady)]) { test.outcome($0, test.socketFlow()) }
                }
            ),
            (
                "F01", "provider not started", Outcome(returned: "allow", resumed: nil), Outcome(returned: "allow", resumed: nil),
                { test, mode in try await test.withProvider(mode, [FakeDecisionBridge()], started: false) { test.outcome($0, test.socketFlow()) } }
            ),
            (
                "F01", "provider stopped", Outcome(returned: "allow", resumed: nil), Outcome(returned: "allow", resumed: nil),
                { test, mode in
                    try await test.withProvider(mode, [FakeDecisionBridge()]) { provider in
                        await provider.stopAndWait()
                        return test.outcome(provider, test.socketFlow())
                    }
                }
            ),
            (
                "F02", "flow is not a socket flow", Outcome(returned: "allow", resumed: nil), Outcome(returned: "allow", resumed: nil),
                { test, mode in try await test.withProvider(mode, [FakeDecisionBridge()]) { test.outcome($0, NEFilterFlow()) } }
            ),
            (
                "F03", "256 flows are already held (the 257th)", Outcome(returned: "drop", resumed: nil), Outcome(returned: "drop", resumed: nil),
                { test, mode in
                    try await test.withProvider(mode, [FakeDecisionBridge()]) { provider in
                        for _ in 0..<256 { XCTAssertEqual(test.kind(provider.handleNewFlow(test.socketFlow())), "pause") }
                        let outcome = test.outcome(provider, test.socketFlow())
                        XCTAssertEqual(provider.failMode.counts.overloaded, 1, "the 257th is counted as overload")
                        return outcome
                    }
                }
            ),
            (
                "F09", "the running bridge loses its service while a flow is held", Outcome(returned: "pause", resumed: "allow"),
                Outcome(returned: "pause", resumed: "drop"),
                { test, mode in
                    let bridge = FakeDecisionBridge()
                    return try await test.withProvider(mode, [bridge]) { test.outcome($0, test.socketFlow()) { bridge.fail(XPCBridgeError.transportFailure) } }
                }
            ),
            (
                "F10", "the provider stops while a flow is held", Outcome(returned: "pause", resumed: nil), Outcome(returned: "pause", resumed: nil),
                { test, mode in
                    try await test.withProvider(mode, [FakeDecisionBridge()]) { provider in
                        let returned = provider.handleNewFlow(test.socketFlow())
                        provider.settle()
                        await provider.stopAndWait()
                        return Outcome(returned: test.kind(returned), resumed: provider.resumed.first.map { test.kind($0.verdict) })
                    }
                }
            ),
            (
                "K33", "the service is lost before handleNewFlow returns", Outcome(returned: "allow", resumed: nil),
                Outcome(returned: "drop", resumed: nil),
                { test, mode in
                    try await test.withProvider(mode, [FakeDecisionBridge(answer: .loseService(XPCBridgeError.transportFailure))]) {
                        test.outcome($0, test.socketFlow())
                    }
                }
            )
        ]
        for row in rows {
            let onOverload = try await row.run(self, .denyOnOverload)
            XCTAssertEqual(onOverload, row.denyOnOverload, "\(row.id) \(row.situation) in denyOnOverload")
            let all = try await row.run(self, .denyAll)
            XCTAssertEqual(all, row.denyAll, "\(row.id) \(row.situation) in denyAll")
        }
    }

    /// Pins invariants.md F08 in denyAll: the provider's own backstop drops a held UDP flow after 8 seconds and cancels the request.
    func testTheProviderBackstopDropsAHeldFlowInDenyAll() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        provider.failMode.learn(.denyAll)
        try await provider.startAndWaitForBridge()
        let flow = socketFlow(protocolNumber: IPPROTO_UDP)
        XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 8)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        XCTAssertEqual(provider.resumed.map { kind($0.verdict) }, ["drop"])
        XCTAssertEqual(bridge.cancelled, [flow.identifier])
        XCTAssertEqual(provider.failMode.counts, FilterAvailabilityReport(withoutDecision: 1, overloaded: 0, denied: 1))
        await provider.stopAndWait()
    }

    // MARK: the bridge in the deny modes

    private func state(_ mode: FilterFailMode) -> FailModeState {
        let state = FailModeState()
        state.learn(mode)
        return state
    }
    private func bridge(
        _ endpoint: NSXPCListenerEndpoint, _ state: FailModeState, udp: TimeInterval = 1, tcp: TimeInterval = 1, interval: TimeInterval = 5,
        clock: any WallClock = SystemClock()
    ) throws -> XPCDecisionBridge {
        try XPCDecisionBridge(
            endpoint: endpoint, daemonPin: XCTUnwrap(pin), handshakeDuration: 1, pollInterval: 0.02, udpDuration: udp, tcpDuration: tcp, clock: clock,
            failMode: state, availabilityInterval: interval)
    }
    private func start(_ bridge: XPCDecisionBridge) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            bridge.start { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
    }
    private func decide(_ bridge: XPCDecisionBridge, _ flow: CapturedFlow) async -> BridgeVerdict {
        await withCheckedContinuation { continuation in bridge.decide(flow) { continuation.resume(returning: $0) } }
    }
    private func flow(id: UUID = UUID(), transport: CapturedFlow.Transport = .tcp, family: Int32 = AF_INET) -> CapturedFlow {
        let udp = transport == .udp
        return CapturedFlow(
            id: id, sourceAppAuditToken: token, sourceProcessAuditToken: token, direction: .outgoing, transport: transport, socketFamily: family,
            socketType: udp ? SOCK_DGRAM : SOCK_STREAM, socketProtocol: udp ? IPPROTO_UDP : IPPROTO_TCP, remote: CapturedEndpoint(host: "192.0.2.7", port: 443),
            observedAt: testObservedAt)
    }

    /// Pins invariants.md F05, F07 and K09 in the deny modes: a flow without an envelope and every unusable reply are denied in denyAll
    /// and still allowed in denyOnOverload; a flow without an envelope is counted and logged as denied.
    func testFlowsWithoutAnEnvelopeAndUnusableRepliesFollowTheMode() async throws {
        let id = UUID()
        let rows: [(String, ScriptedProviderService.Answer)] = [
            ("an error string", .reply(nil, "service failed")),
            ("no data and no error", .reply(nil, nil)),
            ("not JSON", .reply(Data("nonsense".utf8), nil)),
            ("a decision for another flow", .reply(try ScriptedProviderService.evaluation(state: "decided", flowID: UUID(), action: "allow"), nil))
        ]
        for (mode, expected) in [(FilterFailMode.denyOnOverload, BridgeVerdict.allow), (.denyAll, .deny)] {
            let service = ScriptedProviderService()
            let bridge = try bridge(service.endpoint, state(mode))
            defer { bridge.stop() }
            try await start(bridge)
            let lines = LogLines()
            ServiceLog.shared.setSink { category, level, message, _ in if category == .filter { lines.add("\(level.rawValue): \(message)") } }
            let unbuildable = await decide(bridge, flow(family: AF_INET6))
            ServiceLog.shared.setSink(nil)
            XCTAssertEqual(unbuildable, expected, "a flow without an envelope in \(mode.rawValue)")
            XCTAssertEqual(bridge.unbuildableEnvelopeCount, 1)
            XCTAssertEqual(
                lines.all.first?.hasPrefix("error: flow \(expected == .allow ? "allowed" : "denied") without a policy decision: no envelope"), true,
                "\(lines.all)")
            for (name, answer) in rows {
                service.evaluate = answer
                let verdict = await decide(bridge, flow(id: id))
                XCTAssertEqual(verdict, expected, "\(name) in \(mode.rawValue)")
            }
        }
    }

    /// Pins invariants.md F08 in denyAll: a service that never answers is denied at the deadline.
    func testASilentServiceIsDeniedAtTheDeadlineInDenyAll() async throws {
        let service = ScriptedProviderService()
        let clock = ManualClock()
        let bridge = try bridge(service.endpoint, state(.denyAll), udp: 0.3, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        let decided = Task { await self.decide(bridge, self.flow(transport: .udp)) }
        await clock.waitForSleepers(1)
        clock.advance(by: 0.31)
        let verdict = await decided.value
        XCTAssertEqual(verdict, .deny)
    }

    /// Pins invariants.md F04 in the deny modes: the 257th request is denied without an RPC in both, and stopping the bridge denies
    /// the held requests only in denyAll.
    func testThe257thPendingRequestIsDeniedInBothDenyModes() async throws {
        for (mode, held) in [(FilterFailMode.denyOnOverload, BridgeVerdict.allow), (.denyAll, .deny)] {
            let service = ScriptedProviderService()
            let modeState = state(mode)
            let bridge = try bridge(service.endpoint, modeState, udp: 5, tcp: 5)
            try await start(bridge)
            let list = Verdicts()
            for _ in 0..<256 { bridge.decide(flow()) { list.add($0) } }
            let extra = await decide(bridge, flow())
            XCTAssertEqual(extra, .deny, "the 257th in \(mode.rawValue)")
            XCTAssertEqual(modeState.counts.overloaded, 1)
            bridge.stop()
            await until("every held request is answered") { list.count == 256 }
            XCTAssertEqual(list.all, Array(repeating: held, count: 256), "stopping the bridge in \(mode.rawValue)")
        }
    }

    /// Pins invariants.md K33 and X32 in denyAll: a bridge that is not running, or whose handshake was refused, denies within `decide`.
    func testABridgeThatIsNotRunningDeniesInDenyAll() async throws {
        let service = ScriptedProviderService()
        let notStarted = try bridge(service.endpoint, state(.denyAll))
        let early = Verdicts()
        notStarted.decide(flow()) { early.add($0) }
        XCTAssertEqual(early.all, [.deny], "answered within decide")
        notStarted.stop()
        let refusing = ScriptedProviderService(ready: false)
        let refused = try bridge(refusing.endpoint, state(.denyAll))
        do {
            try await start(refused)
            XCTFail("a refused handshake must fail the start")
        } catch {}
        let verdict = await decide(refused, flow())
        XCTAssertEqual(verdict, .deny)
    }

    // MARK: learning the mode

    private func reply(_ mode: FilterFailMode) throws -> ScriptedProviderService.Answer {
        .reply(try WireCoding.encoder.encode(FilterAvailabilityReply(failMode: mode)), nil)
    }

    /// The bridge learns the mode when it starts, asks again from `decide` once the interval has passed, sends its counts with each
    /// request, and keeps the mode and the counts when the service cannot answer.
    func testTheBridgeLearnsTheModeAndReportsItsCounts() async throws {
        let service = ScriptedProviderService()
        service.availability = try reply(.denyOnOverload)
        let clock = ManualClock()
        let modeState = FailModeState()
        let bridge = try bridge(service.endpoint, modeState, interval: 5, clock: clock)
        defer { bridge.stop() }
        try await start(bridge)
        await until("the mode is learned at start") { modeState.current == FailMode(.denyOnOverload) }
        XCTAssertEqual(service.availabilityReports.count, 1)
        for _ in 0..<3 { _ = await decide(bridge, flow(family: AF_INET6)) }
        XCTAssertEqual(service.availabilityReports.count, 1, "no request before the interval")
        service.availability = .reply(nil, "unavailable")
        clock.advance(by: 5)
        _ = await decide(bridge, flow(family: AF_INET6))
        await until("the second request") { service.availabilityReports.count == 2 }
        let second = try WireCoding.decoder.decode(FilterAvailabilityReport.self, from: service.availabilityReports[1])
        XCTAssertEqual(second, FilterAvailabilityReport(withoutDecision: 3, overloaded: 0, denied: 0), "the counts since the last report")
        await until("the failed report's counts are back") { modeState.counts.withoutDecision == 4 }
        XCTAssertEqual(modeState.current, FailMode(.denyOnOverload), "a failed request keeps the mode")
        service.availability = try reply(.denyAll)
        clock.advance(by: 5)
        _ = await decide(bridge, flow(family: AF_INET6))
        await until("the change is learned") { modeState.current == FailMode(.denyAll) }
        let third = try WireCoding.decoder.decode(FilterAvailabilityReport.self, from: service.availabilityReports[2])
        XCTAssertEqual(third.withoutDecision, 4)
        await until("the acknowledged counts are gone") { modeState.counts.withoutDecision == 1 }
    }

    /// Pins the path from the service: the real provider listener serves the mode its host wires in, and `allow` without one.
    func testTheRealServiceHandsTheFilterItsMode() async throws {
        for (wired, expected) in [(FilterFailMode?.some(.denyAll), BridgeVerdict.deny), (nil, .allow)] {
            let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
            var source: (@Sendable () async -> FilterFailMode)?
            if let wired { source = { wired } }
            let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: try XCTUnwrap(pin), coordinator: coordinator, failMode: source)
            listener.activate()
            let modeState = FailModeState()
            let bridge = try bridge(listener.listener.endpoint, modeState)
            try await start(bridge)
            if let wired { await until("the mode reaches the filter") { modeState.current == FailMode(wired) } }
            let verdict = await decide(bridge, flow(family: AF_INET6))
            XCTAssertEqual(verdict, expected, "a flow without an envelope with \(wired?.rawValue ?? "no setting")")
            bridge.stop()
            await listener.stop()
        }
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
