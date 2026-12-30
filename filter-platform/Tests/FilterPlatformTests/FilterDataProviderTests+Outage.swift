import Darwin
import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The service goes away while the filter runs: connections wait for it, for three seconds in one outage, and are asked about when it is
/// back (invariants.md F01, F09).
extension FilterDataProviderTests {
    private func unreachable() -> FakeDecisionBridge { FakeDecisionBridge(startError: XPCBridgeError.notReady) }
    /// A provider whose first bridge has been connected for long enough to count as good, with nothing scheduled.
    private func settledProvider(_ bridges: [FakeDecisionBridge], _ clock: ManualClock) async throws -> RecordingFilterProvider {
        let provider = RecordingFilterProvider(bridges: bridges, clock: clock)
        try await provider.startAndWaitForBridge()
        clock.advance(by: ReconnectBackoff.provenDuration)
        #expect(clock.sleeperCount == 0, "a connected filter without flows schedules nothing")
        return provider
    }
    private func pause(_ count: Int, _ provider: RecordingFilterProvider, protocolNumber: Int32 = IPPROTO_TCP) -> [StubSocketFlow] {
        (0..<count).map { _ in
            let flow = socketFlow(protocolNumber: protocolNumber)
            #expect(kind(provider.handleNewFlow(flow)) == "pause")
            return flow
        }
    }
    /// Loses `bridge` and waits for the first attempt to replace it, which comes at once and is `next`.
    private func lose(_ bridge: FakeDecisionBridge, leaving open: Set<UUID> = [], next: FakeDecisionBridge, _ provider: RecordingFilterProvider) async {
        bridge.fail(leaving: open)
        await provider.waitUntil("an attempt at once") { next.startCount == 1 }
        provider.settle()
    }

    /// The regression this exists for: the service was back after 0.3 s, and until 2 s had passed every connection went through unjudged.
    @Test("a service that is back after 0.3 seconds decides every connection that waited, the oldest first")
    func aServiceThatIsBackSoonDecidesEveryConnection() async throws {
        let clock = ManualClock()
        let (first, away, next) = (FakeDecisionBridge(), unreachable(), FakeDecisionBridge())
        let provider = try await settledProvider([first, away, next], clock)
        let asked = pause(100, provider)
        await clock.waitForSleepers(100)
        clock.advance(by: 1)
        let late = pause(50, provider)
        let open = asked[0].identifier
        await lose(first, leaving: [open], next: away, provider)
        await clock.waitForSleepers(152)
        clock.advance(by: 0.1)
        let new = pause(10, provider)
        await clock.waitForSleepers(162)
        clock.advance(by: 0.2)
        await provider.waitUntil("the next bridge is asked about all") { next.decided.count == 160 }
        let order = next.decided.map(\.id)
        #expect(Set(order[..<100]) == Set(asked.map(\.identifier)))
        #expect(Set(order[100..<150]) == Set(late.map(\.identifier)))
        #expect(Set(order[150...]) == Set(new.map(\.identifier)))
        let wait = try #require(next.wait(of: open))
        #expect(wait.questionWasOpen && abs(wait.duration - 1.3) < 0.001)
        #expect(next.wait(of: asked[1].identifier)?.questionWasOpen == false)
        provider.settle()
        #expect(provider.resumed.isEmpty, "none went through meanwhile")
        for id in order { next.completion(for: id)?(.deny) }
        provider.settle()
        #expect(provider.resumed.count == 160 && provider.resumed.allSatisfy { kind($0.verdict) == "drop" })
        #expect(Set(provider.resumed.map(\.flowID)).count == 160, "each once")
        #expect(provider.failMode.counts == FilterAvailabilityReport())
        #expect(clock.sleeperCount == 0, "and nothing is scheduled any more")
        await provider.stopAndWait()
    }

    @Test(
        "after three seconds the waiting connections get the fail mode, and later ones get it at once",
        arguments: [(FilterProtection.open, "allow"), (.closed, "drop")])
    func afterThreeSecondsTheFailModeDecides(protection: FilterProtection, expected: String) async throws {
        let clock = ManualClock()
        let (first, away) = (FakeDecisionBridge(), unreachable())
        let provider = try await settledProvider([first, away], clock)
        provider.failMode.learn(.allow, protection: protection)
        let before = pause(1, provider)
        await lose(first, leaving: [before[0].identifier], next: away, provider)
        await clock.waitForSleepers(3)
        clock.advance(by: 2)
        let during = pause(1, provider)
        await clock.waitForSleepers(4)
        clock.advance(by: 0.9)
        provider.settle()
        #expect(provider.resumed.isEmpty, "held in a closed state as well")
        clock.advance(by: 0.1)
        await provider.waitUntil("the wait is over") { provider.resumed.count == 2 }
        #expect(Set(provider.resumed.map(\.flowID)) == Set((before + during).map(\.identifier)))
        #expect(provider.resumed.allSatisfy { kind($0.verdict) == expected })
        #expect(kind(provider.handleNewFlow(socketFlow())) == expected, "at once")
        await provider.stopAndWait()
    }

    /// The mode that drops on overload must not take a service that is away for a flood of connections.
    @Test("connection number 257 of an outage counts as one without a service, not as overload")
    func connection257OfAnOutageIsNotOverload() async throws {
        let clock = ManualClock()
        let (first, away) = (FakeDecisionBridge(), unreachable())
        let provider = try await settledProvider([first, away], clock)
        provider.failMode.learn(.denyOnOverload)
        await lose(first, next: away, provider)
        _ = pause(256, provider)
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow")
        #expect(provider.failMode.counts == FilterAvailabilityReport(withoutDecision: 1))
        await provider.stopAndWait()
    }

    @Test("a connection that closes while the service is away is let go of once and not asked about")
    func aConnectionThatClosesDuringTheOutage() async throws {
        let clock = ManualClock()
        let (first, away, next) = (FakeDecisionBridge(), unreachable(), FakeDecisionBridge(answer: .immediately(.allow)))
        let provider = try await settledProvider([first, away, next], clock)
        let flows = pause(2, provider)
        await lose(first, next: away, provider)
        provider.handle(StubFilterReport(flow: flows[0], action: .drop, event: .flowClosed))
        provider.settle()
        #expect(provider.resumed.map(\.flowID) == [flows[0].identifier] && provider.pendingCount == 1)
        await clock.waitForSleepers(3)
        clock.advance(by: 0.25)
        await provider.waitUntil("the other one is decided") { provider.resumed.count == 2 }
        #expect(next.decided.map(\.id) == [flows[1].identifier])
        clock.advance(by: 60)
        provider.settle()
        #expect(provider.resumed.count == 2 && clock.sleeperCount == 0)
        await provider.stopAndWait()
    }

    @Test("a stop while the service is away resumes nothing and leaves no timer")
    func aStopDuringTheOutageLeavesNothingBehind() async throws {
        let clock = ManualClock()
        let (first, away) = (FakeDecisionBridge(), unreachable())
        let provider = try await settledProvider([first, away], clock)
        _ = pause(2, provider)
        await lose(first, next: away, provider)
        await clock.waitForSleepers(4)
        let attempts = provider.makeCount
        await provider.stopAndWait()
        #expect(clock.sleeperCount == 0 && provider.pendingCount == 0)
        clock.advance(by: 60)
        provider.settle()
        #expect(provider.resumed.isEmpty && provider.makeCount == attempts)
    }

    /// macOS drops a paused UDP flow after 10 s, so an outage adds nothing to the time it has.
    @Test("a UDP flow gets no more time for the outage, and one with an open question ends denied")
    func aUDPFlowGetsNoMoreTime() async throws {
        let clock = ManualClock()
        let (first, away) = (FakeDecisionBridge(), unreachable())
        let provider = try await settledProvider([first, away], clock)
        let flows = pause(2, provider, protocolNumber: IPPROTO_UDP)
        let open = flows[0].identifier
        await clock.waitForSleepers(2)
        clock.advance(by: 6)
        await lose(first, leaving: [open], next: away, provider)
        await clock.waitForSleepers(4)
        clock.advance(by: 1.9)
        provider.settle()
        #expect(provider.resumed.isEmpty)
        clock.advance(by: 0.1)
        await provider.waitUntil("both are over after eight seconds") { provider.resumed.count == 2 }
        #expect(provider.resumed.allSatisfy { kind($0.verdict) == ($0.flowID == open ? "drop" : "allow") })
        await provider.stopAndWait()
    }

    @Test("a service that keeps crashing holds connections up once, until a connection to it has lasted")
    func aCrashLoopGetsNoSecondWait() async throws {
        let clock = ManualClock()
        let bridges = (0..<5).map { _ in FakeDecisionBridge() }
        let provider = try await settledProvider(bridges, clock)
        let flow = pause(1, provider)[0]
        await clock.waitForSleepers()
        await lose(bridges[0], next: bridges[1], provider)
        clock.advance(by: 2)
        bridges[1].fail()
        provider.settle()
        await clock.waitForSleepers(3)
        #expect(provider.resumed.isEmpty, "killed twice within two seconds: the rest of the same wait")
        clock.advance(by: 0.25)
        await provider.waitUntil("the third bridge is asked") { bridges[2].decided.map(\.id) == [flow.identifier] }
        clock.advance(by: 2)
        bridges[2].fail()
        await provider.waitUntil("no second wait") { provider.resumed.count == 1 }
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow", "at once")
        await clock.waitForSleepers()
        clock.advance(by: 0.5)
        await provider.waitUntil("the fourth bridge") { bridges[3].startCount == 1 }
        provider.settle()
        clock.advance(by: ReconnectBackoff.provenDuration)
        await lose(bridges[3], next: bridges[4], provider)
        await lose(bridges[4], next: bridges[4], provider)
        _ = pause(1, provider)
        await provider.stopAndWait()
    }

    @Test("an outage without connections schedules the next attempt and nothing else")
    func anOutageWithoutConnectionsSchedulesOnlyTheNextAttempt() async throws {
        let clock = ManualClock()
        let (first, away, next) = (FakeDecisionBridge(), unreachable(), FakeDecisionBridge())
        let provider = try await settledProvider([first, away, next], clock)
        await lose(first, next: away, provider)
        await clock.waitForSleepers()
        #expect(clock.sleeperCount == 1)
        clock.advance(by: 0.25)
        await provider.waitUntil("the service is back") { next.startCount == 1 }
        provider.settle()
        #expect(clock.sleeperCount == 0)
        await provider.stopAndWait()
    }

    /// The bridge can lose its service while `handleNewFlow` still hands it the flow (invariants.md K33).
    @Test("a connection whose service is lost inside handleNewFlow is asked about once by the next bridge")
    func aServiceLostInsideHandleNewFlow() async throws {
        let clock = ManualClock()
        let (first, next) = (FakeDecisionBridge(answer: .loseService), FakeDecisionBridge(answer: .immediately(.deny)))
        let provider = try await settledProvider([first, next], clock)
        let flow = socketFlow()
        let returned = kind(provider.handleNewFlow(flow))
        await provider.waitUntil("the next bridge decides") { next.reports.count == 1 }
        provider.settle()
        // The deny can be there before `handleNewFlow` returns; then that returns it.
        #expect(returned == "drop" ? provider.resumed.isEmpty : provider.resumed.map { kind($0.verdict) } == ["drop"])
        #expect(next.decided.map(\.id) == [flow.identifier] && provider.pendingCount == 0)
        await provider.stopAndWait()
    }
}
