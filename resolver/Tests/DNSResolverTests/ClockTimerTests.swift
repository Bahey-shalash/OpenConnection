import Clocks
import PortsTestSupport
import XCTest
@testable import DNSResolver

final class ClockTimerTests: XCTestCase {
    private let queue = DispatchQueue(label: "local.openconnection.dns.test-timer")

    func testItRunsItsActionOnTheQueueOnceTheClockPassesTheDelay() async throws {
        let clock = ManualClock()
        let fired = Ended()
        _ = ClockTimer(after: 5, clock: clock, queue: queue) { fired.set() }
        await clock.waitForSleepers(1)
        clock.advance(by: 4.9)
        queue.sync {}
        XCTAssertFalse(fired.isSet)
        clock.advance(by: 0.1)
        await until("the timer to fire") { fired.isSet }
    }

    func testACancelledTimerNeverRunsAndLeavesNoSleeper() async throws {
        let clock = ManualClock()
        let fired = Ended()
        let timer = ClockTimer(after: 5, clock: clock, queue: queue) { fired.set() }
        await clock.waitForSleepers(1)
        timer.cancel()
        await until("the timer's sleeper to be removed") { clock.sleeperCount == 0 }
        clock.advance(by: 60)
        queue.sync {}
        XCTAssertFalse(fired.isSet)
    }

    /// The deadline is read when the timer is made, so a clock that moves before the timer's task first runs still fires it.
    func testTheDeadlineIsFixedWhenTheTimerIsMade() async throws {
        let clock = ManualClock()
        let fired = Ended()
        _ = ClockTimer(after: 5, clock: clock, queue: queue) { fired.set() }
        clock.advance(by: 5)
        await until("the timer to fire") { fired.isSet }
    }
}
