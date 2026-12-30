import Foundation
import Synchronization
import Testing

import PortsTestSupport

@testable import DaemonHost

/// The loop both schedulers run on, on a `ManualClock`.
struct ScheduledLoopTests {
    /// The loop starts its body once, sleeps on the clock, and `wake` ends one sleep early without stopping the loop.
    @Test("the loop starts its body once, sleeps on the clock and wakes early")
    func loopStartsItsBodyOnceSleepsOnTheClockAndWakesEarly() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        let passes = Mutex(0)
        loop.start {
            while !Task.isCancelled {
                passes.withLock { $0 += 1 }
                await loop.sleep(until: clock.now().addingTimeInterval(3600))
            }
        }
        loop.start { passes.withLock { $0 += 100 } }
        #expect(loop.isRunning)
        await clock.waitForSleepers(2)
        #expect(passes.withLock { $0 } == 1, "a second start while running does nothing")
        loop.wake()
        await clock.waitForSleepers(2)
        #expect(passes.withLock { $0 } == 2)
        clock.advance(by: 3600)
        await clock.waitForSleepers(2)
        #expect(passes.withLock { $0 } == 3)
        await loop.stop()
        #expect(!loop.isRunning)
    }

    /// A Mac whose clock was a month ahead updated nothing for a month after it was put right. And a clock that moves on while the Mac sleeps,
    /// when uptime stands still, ends the sleep at once.
    @Test("a sleep lasts no longer than it was meant to when the clock is set back, and ends when the clock jumps ahead")
    func aSleepFollowsNeitherClockForTooLong() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        let passes = Mutex(0)
        loop.start {
            while !Task.isCancelled {
                passes.withLock { $0 += 1 }
                await loop.sleep(until: clock.now().addingTimeInterval(120))
            }
        }
        await clock.waitForSleepers(2)
        clock.setWallClock(to: clock.now().addingTimeInterval(-86_400 * 30))
        clock.advance(by: 120)
        await clock.waitForSleepers(2)
        #expect(passes.withLock { $0 } == 2)
        clock.setWallClock(to: clock.now().addingTimeInterval(86_400))
        await clock.waitForSleepers(2)
        #expect(passes.withLock { $0 } == 3)
        await loop.stop()
    }

    @Test("a long sleep wakes nobody before its end")
    func aLongSleepIsOneWake() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        loop.start { while !Task.isCancelled { await loop.sleep(until: clock.now().addingTimeInterval(21_600)) } }
        await clock.waitForSleepers(2)
        #expect(await clock.passQuietly(21_599) == 0)
        #expect(await clock.passQuietly(1) == 1)
        await loop.stop()
    }

    @Test("a wake between two sleeps ends the next one, unless the loop has followed it already")
    func aWakeIsKept() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        loop.wake()
        #expect(await loop.sleep(until: .distantFuture))
        loop.wake()
        loop.forgetWake()
        let sleep = Task { await loop.sleep(until: clock.now().addingTimeInterval(10)) }
        await clock.waitForSleepers(2)
        clock.advance(by: 10)
        #expect(await !sleep.value)
    }

    /// A stop right after the start returns without waiting out the sleep.
    @Test("a stop right after the start returns without waiting out the sleep")
    func stopRightAfterTheStartReturnsWithoutWaitingOutTheSleep() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        loop.start { await loop.sleep(until: clock.now().addingTimeInterval(86_400)) }
        await loop.stop()
        #expect(!loop.isRunning)
    }
}
