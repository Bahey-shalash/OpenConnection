import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

/// The live clock moves by itself, so the contract's sleeps of 0.05 s are real wall time. That is the point of the suite.
@Suite(.tags(.integration))
struct SystemClockIntegrationTests {
    @Test("the system clock meets the clock contract")
    func meetsTheClockContract() async throws {
        try await ClockContract.verify(SystemClock()) { _ in }
    }

    /// A lost notice from macOS: the sleep reads the clock again after its longest time without one, and still ends on time.
    @Test("a wall-time sleep longer than the longest one ends at its deadline")
    func aLongWallSleepEndsAtItsDeadline() async throws {
        let clock = SystemClock(longestWallSleep: 0.02)
        let deadline = clock.now().addingTimeInterval(0.07)
        try await clock.sleep(until: deadline, tolerance: 0)
        #expect(clock.now() >= deadline)
    }

    @Test("a cancelled sleep ends at once, however long it was to last", .timeLimit(.minutes(1)))
    func aCancelledSleepEndsAtOnce() async {
        let clock = SystemClock()
        let wall = Task { try await clock.sleep(until: .distantFuture, tolerance: 60) }
        let uptime = Task { try await clock.sleep(untilUptime: .infinity, tolerance: 60) }
        let elapsed = Task { try await clock.sleep(untilElapsed: .infinity, tolerance: 60) }
        await Task.yield()
        for sleeper in [wall, uptime, elapsed] {
            sleeper.cancel()
            await #expect(throws: CancellationError.self) { try await sleeper.value }
        }
    }
}
