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
        await clock.waitForSleepers(1)
        #expect(passes.withLock { $0 } == 1, "a second start while running does nothing")
        loop.wake()
        await clock.waitForSleepers(1)
        #expect(passes.withLock { $0 } == 2)
        clock.advance(by: 3600)
        await clock.waitForSleepers(1)
        #expect(passes.withLock { $0 } == 3)
        await loop.stop()
        #expect(!loop.isRunning)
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
