import Clocks
import Foundation
import PortsTestSupport
import Testing

struct ManualClockTests {
    @Test("sleepers wake in deadline order, and only when the clock passes their deadline")
    func sleepersWakeInDeadlineOrder() async throws {
        let clock = ManualClock()
        let start = clock.now()
        let order = Recorder()
        let late = Task {
            try await clock.sleep(until: start.addingTimeInterval(20))
            order.add("late")
        }
        let early = Task {
            try await clock.sleep(until: start.addingTimeInterval(10))
            order.add("early")
        }
        await clock.waitForSleepers(2)
        clock.advance(by: 9)
        #expect(clock.sleeperCount == 2)
        clock.advance(by: 1)
        try await early.value
        #expect(order.items == ["early"])
        clock.advance(by: 10)
        try await late.value
        #expect(order.items == ["early", "late"])
    }

    @Test("a cancelled sleeper never stays listed")
    func cancelledSleeperNeverStaysListed() async throws {
        let clock = ManualClock()
        // Cancelling at once races the sleeper being listed; whichever wins, the task ends and nothing stays behind.
        for _ in 0..<500 {
            let sleeper = Task { try await clock.sleep(until: clock.now().addingTimeInterval(3600)) }
            sleeper.cancel()
            do {
                try await sleeper.value
                Issue.record("a cancelled sleep returned normally")
            } catch { #expect(error is CancellationError) }
        }
        #expect(clock.sleeperCount == 0)
    }

    @Test("setting the wall clock wakes due sleepers without moving uptime")
    func settingTheWallClockWakesDueSleepers() async throws {
        let clock = ManualClock()
        let sleeper = Task { try await clock.sleep(until: clock.now().addingTimeInterval(3600)) }
        await clock.waitForSleepers()
        clock.setWallClock(to: clock.now().addingTimeInterval(7200))
        try await sleeper.value
        #expect(clock.uptime() == 0)
    }

    @Test("a wall-clock change neither shortens nor stretches a timeout")
    func wallClockChangeLeavesATimeoutAlone() async throws {
        let clock = ManualClock()
        let ended = Recorder()
        let timeout = Task {
            try await clock.sleep(for: 5)
            ended.add("timeout")
        }
        await clock.waitForSleepers()
        clock.setWallClock(to: clock.now().addingTimeInterval(3600))
        clock.setWallClock(to: clock.now().addingTimeInterval(-7200))
        #expect(clock.sleeperCount == 1, "a wall-clock step does not end an uptime sleep")
        clock.advance(by: 5)
        try await timeout.value
        #expect(ended.items == ["timeout"])
    }

    @Test("a quiet hour counts the moments somebody wakes, not the sleepers", .timeLimit(.minutes(1)))
    func aQuietHourCountsTheMomentsSomebodyWakes() async {
        let clock = ManualClock()
        let loops = [600.0, 600, 900].map { pause in
            Task { while (try? await clock.sleep(for: pause)) != nil {} }
        }
        let told = Task { try? await clock.sleep(untilUptime: .infinity) }
        await clock.waitForSleepers(4)
        #expect(await clock.passQuietly(3_600) == 8, "six times 600 s, and 900 s and 2,700 s")
        #expect(clock.uptime() == 3_600)
        for loop in loops { loop.cancel() }
        told.cancel()
    }

    @Test("it meets the clock contract")
    func meetsTheClockContract() async throws {
        let clock = ManualClock()
        try await ClockContract.verify(clock) { seconds in
            await clock.waitForSleepers()
            clock.advance(by: seconds)
        }
    }
}
