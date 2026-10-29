import Clocks
import Foundation
import Synchronization

/// The loop both background schedulers run on: one task started once, a cancellable sleep on the injected wall clock, and a stop that
/// cancels the sleep and waits for the pass in progress. The schedulers own what a pass does; this owns how it is started, slept and stopped.
final class ScheduledLoop: Sendable {
    private struct Running {
        var loop: Task<Void, Never>?
        var sleeper: Task<Void, Never>?
    }

    private let clock: any WallClock
    private let running = Mutex(Running())

    init(clock: any WallClock) { self.clock = clock }

    var isRunning: Bool { running.withLock { $0.loop != nil } }

    /// Starts `body` once; a second call while it runs does nothing.
    func start(_ body: @escaping @Sendable () async -> Void) {
        running.withLock { state in
            guard state.loop == nil else { return }
            state.loop = Task { await body() }
        }
    }

    /// Cancels the loop and the sleep in progress, then waits for the pass that is running to finish.
    func stop() async {
        let task = running.withLock { state in
            let task = state.loop
            state.loop = nil
            task?.cancel()
            state.sleeper?.cancel()
            return task
        }
        await task?.value
    }

    /// Ends the sleep in progress now, so the loop reads its schedule again.
    func wake() { running.withLock { $0.sleeper?.cancel() } }

    /// Sleeps until `deadline` on the clock; returns early when `wake` or `stop` cancels it.
    func sleep(until deadline: Date) async {
        let clock = clock
        let sleeper = Task<Void, Never> {
            // Cancelling the sleep is how `wake` and `stop` end it; the loop looks at its own cancellation afterwards.
            _ = try? await clock.sleep(until: deadline)
        }
        running.withLock { $0.sleeper = sleeper }
        // Not a child task: when stop() ran before it existed, cancel it here or stop() waits out the whole delay.
        if Task.isCancelled { sleeper.cancel() }
        await sleeper.value
        running.withLock { $0.sleeper = nil }
    }
}
