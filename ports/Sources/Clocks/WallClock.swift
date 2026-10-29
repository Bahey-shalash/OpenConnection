import Foundation

/// The time port. Code that decides by the time (lifetimes, schedules, expiry, timestamps it stores) reads it here and
/// never calls `Date()` itself, so tests can set and advance the time instead of sleeping.
///
/// `now()` is wall time: it can jump when the user or the network changes the clock. `uptime()` is monotonic seconds
/// since an arbitrary origin and is what durations and timeouts are measured with.
public protocol WallClock: Sendable {
    func now() -> Date
    func uptime() -> TimeInterval
    /// Returns once `now()` has reached `deadline`: for schedules set in wall time ("at 03:00", "until this date"). It re-reads
    /// the clock, so a deadline is met after the machine sleeps or the wall clock is set forward. Throws `CancellationError`
    /// when its task is cancelled.
    func sleep(until deadline: Date) async throws
    /// Returns once `uptime()` has reached `deadline`: for timeouts and delays, which a change of the wall clock must neither
    /// cut short nor stretch. Throws `CancellationError` when its task is cancelled.
    func sleep(untilUptime deadline: TimeInterval) async throws
}

extension WallClock {
    /// Sleeps for `seconds` of elapsed time (uptime), whatever happens to the wall clock meanwhile.
    public func sleep(for seconds: TimeInterval) async throws {
        try await sleep(untilUptime: uptime() + seconds)
    }

    /// For conformers that only adapt `now()`: polls `uptime()` with real short sleeps.
    public func sleep(untilUptime deadline: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline - uptime()
            if remaining <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, 0.05) * 1_000_000_000))
        }
    }
}

/// The live clock. Each process builds one in its composition root and passes it down.
public struct SystemClock: WallClock {
    /// The longest single sleep. After each one the clock is read again, which is how a wall-clock step is noticed.
    private let chunk: TimeInterval

    public init(chunk: TimeInterval = 30) { self.chunk = max(chunk, 0.01) }

    public func now() -> Date { Date() }
    public func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(now())
            if remaining <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, chunk) * 1_000_000_000))
        }
    }

    public func sleep(untilUptime deadline: TimeInterval) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline - uptime()
            if remaining <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, chunk) * 1_000_000_000))
        }
    }
}
