import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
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
        let ticker = ServiceTicker.expiry(of: coordinator, interval: 1, clock: clock.clock, alarm: WakeableSleep(clock: clock.clock))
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
        let ticker = ServiceTicker(interval: 10, clock: clock.clock, alarm: WakeableSleep(clock: clock.clock)) { _ in 0 }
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

    /// Pins R-30: the service woke 60 times a minute to find that there was nothing to do.
    @Test("with nothing to do the loop ticks once in five minutes")
    func quietServiceRests() async throws {
        let clock = MutableClock()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []), clock: clock.clock)
        let ticker = ServiceTicker.expiry(of: coordinator, clock: clock.clock, alarm: WakeableSleep(clock: clock.clock))
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        #expect(await clock.manual.passQuietly(3_600) == 12)
        await ticker.stop()
        #expect(clock.manual.sleeperCount == 0)
    }

    @Test("new work is done an interval after it came, together with what follows it, and the loop rests again")
    func newWorkEndsTheRest() async throws {
        let clock = MutableClock()
        let alarm = WakeableSleep(clock: clock.clock)
        let ticker = ServiceTicker(interval: 1, clock: clock.clock, alarm: alarm) { _ in nil }
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        clock.advance(100)
        alarm.wake()
        await clock.manual.waitForNextWake(in: 1)
        alarm.wake()
        clock.advance(1)
        await clock.manual.waitForNextWake(in: ServiceTicker.longestRest)
        #expect(await ticker.tickCount == 2)
        await ticker.stop()
    }

    @Test("work that says when it is due next is asked then, and never more often than the interval", arguments: [(40.0, 40.0), (0.2, 1), (9_000, 300)])
    func dueWork(due: TimeInterval, wait: TimeInterval) async throws {
        let clock = MutableClock()
        let ticker = ServiceTicker(interval: 1, clock: clock.clock, alarm: WakeableSleep(clock: clock.clock)) { _ in due }
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        #expect(clock.manual.secondsUntilNextWake == wait)
        await ticker.stop()
    }

    /// Everything that has to be written ends the rest by itself: a connection, the build of a program, a refused call.
    @Test("a connection is written a second after it was decided, and then nothing wakes the service any more")
    func trafficEndsTheRest() async throws {
        let clock = MutableClock()
        let alarm = WakeableSleep(clock: clock.clock)
        let scratch = ScratchFolder("ticker")
        let hub = try TrafficStatsHub(
            directory: try scratch.privateDirectory(), key: SymmetricKey(size: .bits256), durable: false, clock: clock.clock, onWork: { alarm.wake() })
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [Rule(id: "r", action: .allow, priority: 1)]), clock: clock.clock, observer: hub)
        let ticker = ServiceTicker.expiry(of: coordinator, clock: clock.clock, alarm: alarm) { now in
            await hub.settle()
            await hub.saveBuilds(at: now)
            return await hub.secondsUntilDue()
        }
        await ticker.start()
        await clock.manual.waitForSleepers(1)
        let before = await hub.status().generation ?? 0
        var flow = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
            remotePort: 443, timestamp: clock.now)
        flow.loginSessionID = "s"
        _ = try await coordinator.evaluate(flow, principal: AgentPrincipal(userID: 501, sessionID: "s"))
        await clock.manual.waitForNextWake(in: 1)
        clock.advance(1)
        await clock.manual.waitForNextWake(in: ServiceTicker.longestRest)
        #expect(await hub.status().generation == before + 1)
        #expect(hub.builds.note(program: "/bin/a", codeHash: Data([1]), at: Int64(clock.now.timeIntervalSince1970)))
        #expect(await hub.secondsUntilDue() == TrafficStatsHub.buildSaveDelay)
        await ticker.stop()
    }

    @Test("a build that waits is written with the next tick after the clock was set back, not when it has caught up")
    func aClockSetBack() async throws {
        let clock = MutableClock()
        let scratch = ScratchFolder("builds")
        let hub = try TrafficStatsHub(
            directory: try scratch.privateDirectory(), key: SymmetricKey(size: .bits256), durable: false, clock: clock.clock)
        #expect(hub.builds.note(program: "/bin/a", codeHash: Data([1]), at: Int64(clock.now.timeIntervalSince1970)))
        clock.manual.setWallClock(to: clock.now.addingTimeInterval(-86_400))
        #expect(await hub.secondsUntilDue() == TrafficStatsHub.buildSaveDelay)
        await hub.saveBuilds(at: clock.now)
        #expect(await hub.secondsUntilDue() == nil, "nothing wakes the service any more")
    }
}
