import Clocks
import Foundation

/// A one-shot, cancellable timer on a `WallClock` whose action runs on a dispatch queue: the clock-driven form of
/// `queue.asyncAfter(deadline:execute:)` with a `DispatchWorkItem`. The deadline is read when the timer is made, not when its
/// task first runs, so a test clock that moves right after scheduling still fires it. After `cancel()` the action never runs.
final class ClockTimer {
    private let item: DispatchWorkItem
    private let task: Task<Void, Never>

    init(after delay: TimeInterval, clock: any WallClock, queue: DispatchQueue, _ action: @escaping @Sendable () -> Void) {
        let item = DispatchWorkItem(block: action)
        let deadline = clock.uptime() + delay
        self.item = item
        task = Task {
            do { try await clock.sleep(untilUptime: deadline) } catch { return }
            queue.async(execute: item)
        }
    }

    func cancel() {
        item.cancel()
        task.cancel()
    }
}

extension WallClock {
    /// Whether more than `limit` seconds of wall time have passed since `start`. After the clock was set back nobody knows, so it counts as passed.
    func hasPassed(_ limit: TimeInterval, since start: Date) -> Bool { !(0...limit).contains(now().timeIntervalSince(start)) }
}
