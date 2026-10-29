import Clocks
import Foundation

/// The "one query, one deadline, exactly one completion" lifecycle that every upstream exchange needs (SRP-RES-03). It owns the
/// caller's continuation, the outcome, the deadline timer and the cancel hook, so the Network.framework exchange, the URLSession
/// exchange and the DoH pool's request cannot drift apart on a cancel race. Each of them adds only what it must undo when the
/// exchange ends. An exchange is confined to one serial `queue`: `finish` and the three closures run there, and `run` is the
/// only call that may come from elsewhere.
final class DeadlineExchange<Value: Sendable> {
    private let queue: DispatchQueue
    private let clock: any WallClock
    private var continuation: CheckedContinuation<Value, Error>?
    private var timer: ClockTimer?
    /// How the exchange ended; nil while it runs. An outcome that is set before the exchange starts (cancelled before it ran)
    /// ends the start at once with that outcome.
    private(set) var outcome: Result<Value, Error>?

    init(queue: DispatchQueue, clock: any WallClock) {
        self.queue = queue
        self.clock = clock
    }

    /// Suspends the calling task until the exchange ends. `start` runs on the queue once the continuation is held and the deadline is
    /// armed, `expire` on the queue when `timeout` seconds pass first, and `cancel` on the queue when the calling task is
    /// cancelled. Each of the three ends the exchange through `finish`.
    func run(
        timeout: TimeInterval, start: @escaping @Sendable () -> Void, expire: @escaping @Sendable () -> Void, cancel: @escaping @Sendable () -> Void
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                queue.async { self.begin(next, timeout: timeout, start: start, expire: expire) }
            }
        } onCancel: {
            queue.async(execute: cancel)
        }
    }

    private func begin(
        _ next: CheckedContinuation<Value, Error>, timeout: TimeInterval, start: @Sendable () -> Void, expire: @escaping @Sendable () -> Void
    ) {
        if let outcome {
            next.resume(with: outcome)
            return
        }
        continuation = next
        timer = ClockTimer(after: timeout, clock: clock, queue: queue, expire)
        start()
    }

    /// Ends the exchange with `result` unless it has ended already: stops the deadline, runs `cleanup`, then resumes the caller.
    /// Returns false when an earlier call had ended it, and then does nothing.
    @discardableResult
    func finish(_ result: Result<Value, Error>, cleanup: () -> Void = {}) -> Bool {
        guard outcome == nil else { return false }
        outcome = result
        timer?.cancel()
        timer = nil
        cleanup()
        continuation?.resume(with: result)
        continuation = nil
        return true
    }
}
