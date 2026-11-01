import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import Testing
import TrafficStats

@testable import PolicyService

/// The ticker that expires prompts and sweeps ended processes, on a manual clock.
struct ServiceTickerTests {
    @Test("prompt deadlines expire on the service clock without any RPC")
    func promptDeadlinesExpireOnTheServiceClockWithoutAnyRPC() async throws {
        let clock = MutableClock()
        let recorder = EventRecorder()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []), askDuration: 30, clock: clock.clock, observer: recorder)
        var flow = Flow(
            id: "slow", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: clock.now)
        flow.loginSessionID = "s"
        guard case .pending = try await coordinator.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s")) else {
            Issue.record("Expected a prompt")
            return
        }
        let next = await coordinator.nextDeadline()
        #expect(next == clock.now.addingTimeInterval(30))
        let ticker = ServiceTicker.expiry(of: coordinator, interval: 1, clock: clock.clock)
        await ticker.start()
        // The first tick runs at once; then the loop sleeps for one interval of elapsed time.
        await clock.manual.waitForSleepers(1)
        var pendingCount = await coordinator.pendingCount
        #expect(pendingCount == 1, "not yet expired")
        var ticks = await ticker.tickCount
        #expect(ticks == 1)
        clock.advance(0.5)
        #expect(clock.manual.sleeperCount == 1, "half an interval wakes nothing")
        clock.advance(28.5)
        await clock.manual.waitForSleepers(1)
        pendingCount = await coordinator.pendingCount
        #expect(pendingCount == 1, "deadline is inclusive at 30 s only after the clock reaches it")
        ticks = await ticker.tickCount
        #expect(ticks == 2, "one tick per wake, however far the clock jumped")
        clock.advance(1.5)
        await clock.manual.waitForSleepers(1)
        pendingCount = await coordinator.pendingCount
        #expect(pendingCount == 0, "the scheduler expired the prompt with no RPC")
        #expect(recorder.events.map(\.source) == [.promptExpired])
        #expect(recorder.events.first?.decision.action == .deny)
        ticks = await ticker.tickCount
        #expect(ticks == 3)
        await ticker.stop()
        let running = await ticker.isRunning
        #expect(!running)
        #expect(clock.manual.sleeperCount == 0, "stop cancels the pending sleep")
    }

    /// The gap between ticks is elapsed time: setting the wall clock back neither stalls the loop nor fires it early.
    @Test("ticker interval ignores wall clock changes")
    func tickerIntervalIgnoresWallClockChanges() async throws {
        let clock = MutableClock()
        let ticker = ServiceTicker(interval: 10, clock: clock.clock) { _ in }
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        clock.manual.setWallClock(to: clock.now.addingTimeInterval(-3600))
        #expect(clock.manual.sleeperCount == 1, "a wall-clock step does not wake the loop")
        clock.advance(10)
        await clock.manual.waitForSleepers(1)
        let ticks = await ticker.tickCount
        #expect(ticks == 2, "the loop ticks after ten seconds of elapsed time")
        await ticker.stop()
    }
}
