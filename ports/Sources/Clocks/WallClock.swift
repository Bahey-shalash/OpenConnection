import Foundation

/// The time port. Code that decides by the time (lifetimes, schedules, expiry, timestamps it stores) reads it here and
/// never calls `Date()` itself, so tests can set and advance the time instead of sleeping.
///
/// `now()` is wall time: it can jump when the user or the network changes the clock. `uptime()` is monotonic seconds
/// since an arbitrary origin and is what durations and timeouts are measured with. It stands still while the Mac sleeps, so whatever
/// must not outlast its time, such as a permission, is measured with `elapsed()`.
///
/// `tolerance` is how much later than its deadline a sleep may end, so that macOS can wake the processor once for several timers.
public protocol WallClock: Sendable {
    func now() -> Date
    func uptime() -> TimeInterval
    /// Monotonic seconds since an arbitrary origin that run on while the Mac sleeps. Like uptime, nobody can set them.
    func elapsed() -> TimeInterval
    /// Returns once `now()` has reached `deadline`: for schedules set in wall time ("at 03:00", "until this date"). A deadline is met
    /// after the machine sleeps or the wall clock is set forward. Throws `CancellationError` when its task is cancelled.
    func sleep(until deadline: Date, tolerance: TimeInterval) async throws
    /// Returns once `uptime()` has reached `deadline`: for timeouts and delays, which a change of the wall clock must neither
    /// cut short nor stretch. Throws `CancellationError` when its task is cancelled.
    func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws
    /// Returns once `elapsed()` has reached `deadline`, right after waking if that was while the Mac slept. Throws `CancellationError`
    /// when its task is cancelled.
    func sleep(untilElapsed deadline: TimeInterval, tolerance: TimeInterval) async throws
}

extension WallClock {
    /// `sleep(until:tolerance:)` with the tolerance of an ordinary timer.
    public func sleep(until deadline: Date) async throws {
        try await sleep(until: deadline, tolerance: ordinaryTolerance(of: deadline.timeIntervalSince(now())))
    }
    /// `sleep(untilUptime:tolerance:)` with the tolerance of an ordinary timer.
    public func sleep(untilUptime deadline: TimeInterval) async throws {
        try await sleep(untilUptime: deadline, tolerance: ordinaryTolerance(of: deadline - uptime()))
    }
    /// Sleeps for `seconds` of elapsed time (uptime), whatever happens to the wall clock meanwhile.
    public func sleep(for seconds: TimeInterval) async throws {
        try await sleep(untilUptime: uptime() + seconds)
    }
    /// A tenth of the wait, as macOS gives a timer that asks for nothing else, and at most a second.
    private func ordinaryTolerance(of seconds: TimeInterval) -> TimeInterval { min(max(seconds, 0) / 10, 1) }

    /// For conformers that only adapt `now()`: polls `uptime()` with real short sleeps.
    public func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline - uptime()
            if remaining <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, 0.05) * 1_000_000_000))
        }
    }
}

/// The live clock. Each process builds one in its composition root and passes it down. A sleep costs one wakeup, at its deadline.
public struct SystemClock: WallClock {
    /// The longest a wall-time sleep goes without reading the clock. macOS moves a wall-time timer itself when the clock is set or the
    /// Mac wakes; this bounds how late a sleep ends should that ever fail.
    public static let longestWallSleep: TimeInterval = 600
    private let longest: TimeInterval

    public init(longestWallSleep: TimeInterval = SystemClock.longestWallSleep) { longest = max(longestWallSleep, 0.01) }

    public func now() -> Date { Date() }
    public func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// The raw clock counts sleep, and no correction of the time moves it.
    public func elapsed() -> TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    public func sleep(until deadline: Date, tolerance: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let now = now()
            let remaining = deadline.timeIntervalSince(now)
            if remaining <= 0 { return }
            let next = Self.step(remaining: remaining, tolerance: tolerance, longest: longest)
            try await WallTimer().wait(until: next.wait < remaining ? now.addingTimeInterval(next.wait) : deadline, tolerance: next.tolerance)
        }
    }

    /// The next timer of a wall-time sleep with `remaining` seconds to go: the whole rest, or the longest one with a wide tolerance.
    static func step(remaining: TimeInterval, tolerance: TimeInterval, longest: TimeInterval) -> (wait: TimeInterval, tolerance: TimeInterval) {
        remaining <= longest ? (remaining, tolerance) : (longest, min(longest / 10, remaining - longest + tolerance))
    }

    public func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline - uptime()
            if remaining <= 0 { return }
            // The suspending clock is the one `systemUptime` reads: both stand still while the Mac sleeps. A year stands for "never", which
            // the clock's own arithmetic could not hold.
            try await Task.sleep(
                until: .now.advanced(by: .seconds(min(remaining, 31_536_000))), tolerance: .seconds(max(tolerance, 0)), clock: .suspending)
        }
    }

    public func sleep(untilElapsed deadline: TimeInterval, tolerance: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline - elapsed()
            if remaining <= 0 { return }
            try await Task.sleep(
                until: .now.advanced(by: .seconds(min(remaining, 31_536_000))), tolerance: .seconds(max(tolerance, 0)), clock: .continuous)
        }
    }
}
