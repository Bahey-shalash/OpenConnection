import Clocks
import Foundation
import Synchronization

/// A one-shot, cancellable timer on a `WallClock` whose action runs on a dispatch queue: the clock-driven form of
/// `queue.asyncAfter(deadline:execute:)` with a `DispatchWorkItem`. The deadline is read when the timer is made, not when its
/// task first runs, so a test clock that moves right after scheduling still fires it. After `cancel()` the action never runs: like
/// a cancelled work item, it checks for cancellation when it starts on the queue.
final class ClockTimer: Sendable {
    private final class Cancellation: Sendable {
        let requested = Atomic<Bool>(false)
    }
    private let cancellation: Cancellation
    private let task: Task<Void, Never>

    init(after delay: TimeInterval, clock: any WallClock, queue: DispatchQueue, _ action: @escaping @Sendable () -> Void) {
        let cancellation = Cancellation()
        self.cancellation = cancellation
        let deadline = clock.uptime() + delay
        task = Task {
            do { try await clock.sleep(untilUptime: deadline) } catch { return }
            queue.async {
                guard !cancellation.requested.load(ordering: .acquiring) else { return }
                action()
            }
        }
    }

    func cancel() {
        cancellation.requested.store(true, ordering: .releasing)
        task.cancel()
    }
}
