import Clocks
import Foundation
import Synchronization

/// The loop the background schedulers run on: one task started once, a cancellable sleep on the injected clock, and a stop that cancels the
/// sleep and waits for the pass in progress. The schedulers own what a pass does; this owns how it is started, slept and stopped.
final class ScheduledLoop: Sendable {
    /// A schedule is never so exact that macOS may not wake the Mac once for it and something else.
    static let longestTolerance: TimeInterval = 60

    private let clock: any WallClock
    private let alarm: WakeableSleep
    private let loop = Mutex<Task<Void, Never>?>(nil)

    init(clock: any WallClock) {
        self.clock = clock
        alarm = WakeableSleep(clock: clock)
    }

    var isRunning: Bool { loop.withLock { $0 != nil } }

    /// Starts `body` once; a second call while it runs does nothing.
    func start(_ body: @escaping @Sendable () async -> Void) {
        loop.withLock { loop in
            guard loop == nil else { return }
            loop = Task { await body() }
        }
    }

    /// Cancels the loop and the sleep in progress, then waits for the pass that is running to finish.
    func stop() async {
        let task = loop.withLock { loop in
            defer { loop = nil }
            loop?.cancel()
            return loop
        }
        await task?.value
    }

    /// Ends the sleep in progress, or the next one, so the loop reads its schedule again.
    func wake() { alarm.wake() }
    /// Forgets a wake the loop has already followed in another way.
    func forgetWake() { alarm.clear() }

    /// Sleeps until `deadline` on the clock, and no longer than it is away now: a clock that is set back would otherwise hold up the loop until
    /// it reaches the old time again. A deadline that passed while the Mac slept, when uptime stands still, ends the sleep right after waking.
    /// Returns early when `wake` or `stop` ends it, and whether that was `wake`.
    @discardableResult
    func sleep(until deadline: Date) async -> Bool {
        let seconds = max(deadline.timeIntervalSince(clock.now()), 0)
        return await alarm.sleep(untilUptime: clock.uptime() + seconds, or: deadline, tolerance: min(seconds / 10, Self.longestTolerance))
    }
}
