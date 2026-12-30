import Clocks
import Foundation
import PortsTestSupport
import Testing

@Suite(.timeLimit(.minutes(1)))
struct WakeableSleepTests {
    private let clock = ManualClock()
    private let alarm: WakeableSleep
    init() { alarm = WakeableSleep(clock: clock) }

    @Test("a sleep ends at its deadline, and a wake ends it before")
    func aSleepEndsAtItsDeadlineOrAtAWake() async {
        async let first = alarm.sleep(untilUptime: 100, tolerance: 0)
        await clock.waitForSleepers()
        clock.advance(by: 100)
        #expect(await !first)
        async let second = alarm.sleep(untilUptime: 1_000, tolerance: 0)
        await clock.waitForSleepers()
        alarm.wake()
        #expect(await second)
        #expect(clock.sleeperCount == 0)
        #expect(clock.uptime() == 100)
    }

    @Test("a wake while nobody sleeps ends the next sleep, and only that one")
    func aWakeWhileNobodySleepsIsKept() async {
        alarm.wake()
        alarm.wake()
        #expect(await alarm.sleep(untilUptime: 100, tolerance: 0))
        async let next = alarm.sleep(untilUptime: 100, tolerance: 0)
        await clock.waitForSleepers()
        clock.advance(by: 100)
        #expect(await !next)
        alarm.wake()
        alarm.clear()
        async let last = alarm.sleep(untilUptime: 200, tolerance: 0)
        await clock.waitForSleepers()
        clock.advance(by: 100)
        #expect(await !last)
    }

    /// Uptime stands still while the Mac sleeps, and a wall clock that is set back never gets to the old time: whichever comes first counts.
    @Test("a sleep with a date ends when the wall clock jumps over it, and no later than it was away")
    func aSleepWithADateFollowsBothClocks() async {
        async let asleep = alarm.sleep(untilUptime: 600, or: clock.now().addingTimeInterval(600), tolerance: 0)
        await clock.waitForSleepers(2)
        clock.setWallClock(to: clock.now().addingTimeInterval(86_400))
        #expect(await !asleep)
        async let setBack = alarm.sleep(untilUptime: 600, or: clock.now().addingTimeInterval(600), tolerance: 0)
        await clock.waitForSleepers(2)
        clock.setWallClock(to: clock.now().addingTimeInterval(-86_400 * 30))
        #expect(clock.sleeperCount == 2)
        clock.advance(by: 600)
        #expect(await !setBack)
        #expect(clock.sleeperCount == 0)
    }

    @Test("a cancelled loop does not wait out its sleep")
    func aCancelledTaskReturnsAtOnce() async {
        let task = Task { [alarm] in await alarm.sleep(untilUptime: .infinity, tolerance: 0) }
        await clock.waitForSleepers()
        task.cancel()
        #expect(await !task.value)
        #expect(clock.sleeperCount == 0)
    }
}
