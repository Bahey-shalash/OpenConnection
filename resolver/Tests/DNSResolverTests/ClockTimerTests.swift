import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DNSResolver

struct ClockTimerTests {
    private let queue = DispatchQueue(label: "local.openconnection.dns.test-timer")

    @Test("a timer runs its action on the queue once the clock passes the delay")
    func timerRunsItsActionOnceTheClockPassesTheDelay() async {
        let clock = ManualClock()
        let fired = LockedBox(false)
        _ = ClockTimer(after: 5, clock: clock, queue: queue) { fired.value = true }
        await clock.waitForSleepers(1)
        clock.advance(by: 4.9)
        queue.sync {}
        #expect(!fired.value)
        clock.advance(by: 0.1)
        await until("the timer to fire") { fired.value }
    }

    @Test("a cancelled timer never runs and leaves no sleeper")
    func cancelledTimerNeverRunsAndLeavesNoSleeper() async {
        let clock = ManualClock()
        let fired = LockedBox(false)
        let timer = ClockTimer(after: 5, clock: clock, queue: queue) { fired.value = true }
        await clock.waitForSleepers(1)
        timer.cancel()
        await until("the timer's sleeper to be removed") { clock.sleeperCount == 0 }
        clock.advance(by: 60)
        queue.sync {}
        #expect(!fired.value)
    }

    /// The deadline is read when the timer is made, so a clock that moves before the timer's task first runs still fires it.
    @Test("a timer fixes its deadline when it is made")
    func timerFixesItsDeadlineWhenItIsMade() async {
        let clock = ManualClock()
        let fired = LockedBox(false)
        _ = ClockTimer(after: 5, clock: clock, queue: queue) { fired.value = true }
        clock.advance(by: 5)
        await until("the timer to fire") { fired.value }
    }
}
