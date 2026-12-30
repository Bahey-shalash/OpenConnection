import Clocks
import Darwin
import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The filter provider driven over scripted bridges, without NetworkExtension and without a service: the reconnect back-off, the
/// backstop timers and the forwarding of the OS reports (SRP-PLAT-01), written against the provider before its split. The fail-mode
/// tables of the provider are in `FilterDataProviderTests+NoDecision` and `FilterDataProviderTests+DenyModes`.
///
/// The bridges are `FakeDecisionBridge`s and time is a `ManualClock` where a test waits on a timer, so nothing here touches XPC or
/// Security. The flows carry a fixed audit token, which the fake bridge never resolves.
struct FilterDataProviderTests {
    /// Any 32 bytes make an audit token for a flow whose bridge is a fake.
    let token = Data(repeating: 7, count: 32)

    func socketFlow(id: UUID = UUID(), protocolNumber: Int32 = IPPROTO_TCP) -> StubSocketFlow {
        StubSocketFlow(id: id, token: token, protocolNumber: protocolNumber)
    }
    func kind(_ verdict: NEFilterVerdict) -> String { VerdictKind.of(verdict)?.rawValue ?? "unknown" }

    /// What the provider did with one flow: the verdict `handleNewFlow` returned and how it resumed the flow afterwards.
    struct Outcome: Equatable, Sendable {
        let returned: String
        let resumed: String?
    }

    /// Starts a provider over `bridges` (in `mode`, when one is given), runs `body`, and always stops the provider again.
    func withProvider(
        _ bridges: [FakeDecisionBridge], mode: FilterFailMode? = nil, started: Bool = true, clock: any WallClock = SystemClock(),
        _ body: (RecordingFilterProvider) async throws -> Outcome
    ) async throws -> Outcome {
        let provider = RecordingFilterProvider(bridges: bridges, clock: clock)
        if let mode { provider.failMode.learn(mode) }
        if started { try await provider.startAndWaitForBridge() }
        let outcome: Outcome
        do { outcome = try await body(provider) } catch {
            await provider.stopAndWait()
            throw error
        }
        await provider.stopAndWait()
        return outcome
    }
    func outcome(_ provider: RecordingFilterProvider, _ flow: NEFilterFlow, then act: () -> Void = {}) -> Outcome {
        let returned = provider.handleNewFlow(flow)
        provider.settle()
        act()
        provider.settle()
        return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
    }

    /// What a flow gets when the service has been away for longer than flows wait for it.
    func outcomeOfALongAbsence(in mode: FilterFailMode? = nil) async throws -> Outcome {
        let clock = ManualClock()
        return try await withProvider([FakeDecisionBridge(startError: XPCBridgeError.notReady)], mode: mode, clock: clock) { provider in
            await provider.outlastTheHold(clock)
            return outcome(provider, socketFlow())
        }
    }
    /// What a held flow gets when its bridge loses the service, right after the hand-over or inside of it, and the service stays away.
    func outcomeOfALoss(in mode: FilterFailMode? = nil, _ answer: FakeDecisionBridge.Answer = .silent) async throws -> Outcome {
        let clock = ManualClock()
        let bridges = [FakeDecisionBridge(answer: answer), FakeDecisionBridge(startError: XPCBridgeError.notReady)]
        return try await withProvider(bridges, mode: mode, clock: clock) { provider in
            clock.advance(by: ReconnectBackoff.provenDuration)
            let returned = provider.handleNewFlow(socketFlow())
            bridges[0].fail()
            await provider.waitUntil("an attempt to reconnect") { bridges[1].startCount > 0 }
            await clock.waitForSleepers(3)  // the flow's own limit, the end of the wait and the next attempt
            #expect(provider.resumed.isEmpty, "it waits for the service to come back")
            clock.advance(by: BridgeConnection.holdDuration)
            await provider.waitUntil("the flow is let go of") { !provider.resumed.isEmpty }
            return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
        }
    }

    /// Moves the clock to just before `delay` and then to it, and checks that one connection attempt comes exactly at the end.
    private func expectAttempt(after delay: TimeInterval, _ provider: RecordingFilterProvider, _ clock: ManualClock) async {
        let attempts = provider.makeCount
        await clock.waitForSleepers(1)
        clock.advance(by: delay / 2)
        provider.settle()
        #expect(provider.makeCount == attempts, "no attempt before \(delay) s")
        clock.advance(by: delay / 2)
        await provider.waitUntil("an attempt after \(delay) s") { provider.makeCount == attempts + 1 }
        provider.settle()
    }

    /// The first attempt comes at once; the pause between the next ones grows and stays at 5 s.
    @Test("the pauses between attempts to connect grow up to five seconds")
    func thePausesBetweenAttemptsGrowUpToFiveSeconds() async throws {
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], clock: clock)
        try await provider.startAndWaitForBridge()
        for delay in [0.25, 0.5, 1, 2, 5, 5] { await expectAttempt(after: delay, provider, clock) }
        await provider.stopAndWait()
    }

    /// A bridge that lasted is replaced at once; one that broke soon after it connected waits for the next pause.
    @Test("a connection that lasted is replaced at once, a short one after the next pause")
    func aConnectionThatLastedIsReplacedAtOnce() async throws {
        let clock = ManualClock()
        let unreachable = [FakeDecisionBridge(startError: XPCBridgeError.notReady), FakeDecisionBridge(startError: XPCBridgeError.notReady)]
        let (first, second, third) = (FakeDecisionBridge(), FakeDecisionBridge(), FakeDecisionBridge())
        let provider = RecordingFilterProvider(bridges: unreachable + [first, second, third], clock: clock)
        try await provider.startAndWaitForBridge()
        await expectAttempt(after: 0.25, provider, clock)
        await expectAttempt(after: 0.5, provider, clock)
        #expect(first.startCount == 1)
        clock.advance(by: 9)
        first.fail()
        provider.settle()
        await expectAttempt(after: 1, provider, clock)
        #expect(second.startCount == 1)
        clock.advance(by: 10)
        second.fail()
        await provider.waitUntil("an attempt at once") { third.startCount == 1 }
        await provider.stopAndWait()
    }

    /// The provider's own backstop allows a held TCP flow after 30 seconds, not before, and cancels its request.
    @Test("the provider allows a held TCP flow after thirty seconds")
    func theProviderAllowsAHeldTCPFlowAfterThirtySeconds() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        try await provider.startAndWaitForBridge()
        let flow = StubSocketFlow(token: token, protocolNumber: IPPROTO_TCP)
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 29.5)
        provider.settle()
        #expect(provider.resumed.isEmpty, "still held at 29.5 seconds")
        #expect(bridge.cancelled.isEmpty)
        clock.advance(by: 0.5)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["allow"])
        #expect(bridge.cancelled == [flow.identifier])
        await provider.stopAndWait()
    }

    /// Statistics and close reports of allowed and dropped flows reach the bridge with the OS counters; other events and actions,
    /// and every report after a stop, do not.
    @Test("only statistics and close reports of allowed or dropped flows reach the bridge")
    func onlyStatisticsAndCloseReportsOfAllowedOrDroppedFlowsReachTheBridge() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flow = StubSocketFlow(token: token)
        let reports = [
            StubFilterReport(flow: flow, action: .allow, event: .statistics, inbound: 10, outbound: 20),
            StubFilterReport(flow: flow, action: .drop, event: .flowClosed, inbound: 1, outbound: 2),
            StubFilterReport(flow: flow, action: .allow, event: .newFlow, inbound: 5, outbound: 5),
            StubFilterReport(flow: flow, action: .allow, event: .dataDecision, inbound: 5, outbound: 5),
            StubFilterReport(flow: flow, action: .filterData, event: .statistics, inbound: 5, outbound: 5),
            StubFilterReport(flow: nil, action: .allow, event: .statistics, inbound: 5, outbound: 5)
        ]
        for report in reports { provider.handle(report) }
        provider.settle()
        #expect(
            bridge.reports == [
                FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .allow, sent: 20, received: 10, closed: false),
                FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .deny, sent: 2, received: 1, closed: true)
            ])
        await provider.stopAndWait()
        provider.handle(StubFilterReport(flow: flow, action: .allow, event: .statistics, inbound: 30, outbound: 40))
        provider.settle()
        #expect(bridge.reports.count == 2, "nothing is forwarded after a stop")
    }
}
