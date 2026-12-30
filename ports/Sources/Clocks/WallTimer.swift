import Foundation
import Synchronization

/// One wait for a moment of wall time. A Dispatch timer with a wall-clock deadline is moved by macOS when the clock is set, and is due at
/// once after a sleep it fell into, so nothing has to look at the clock in between.
final class WallTimer: Sendable {
    private struct State {
        var timer: (any DispatchSourceTimer)?
        var waiting: CheckedContinuation<Void, any Error>?
        var isCancelled = false
    }
    private let state = Mutex(State())

    func wait(until deadline: Date, tolerance: TimeInterval) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { start($0, deadline: deadline, tolerance: tolerance) }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func start(_ waiting: CheckedContinuation<Void, any Error>, deadline: Date, tolerance: TimeInterval) {
        let seconds = deadline.timeIntervalSince1970
        let whole = seconds.rounded(.down)
        let due = DispatchWallTime(timespec: timespec(tv_sec: Int(whole), tv_nsec: Int((seconds - whole) * 1_000_000_000)))
        let isCancelled = state.withLock { state in
            guard !state.isCancelled else { return true }
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(wallDeadline: due, leeway: .milliseconds(Int(max(tolerance, 0) * 1_000)))
            timer.setEventHandler { self.finish(.success(())) }
            state.waiting = waiting
            state.timer = timer
            timer.activate()
            return false
        }
        if isCancelled { waiting.resume(throwing: CancellationError()) }
    }

    private func finish(_ result: Result<Void, any Error>) {
        let waiting = state.withLock { state in
            if case .failure = result { state.isCancelled = true }
            state.timer?.cancel()
            state.timer = nil
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume(with: result)
    }
}
