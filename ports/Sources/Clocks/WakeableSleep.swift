import Foundation
import Synchronization

/// The sleep of a loop that works when there is something to do: it ends at a deadline or as soon as `wake` is called, whichever comes first.
/// A wake while nobody sleeps is kept and ends the next sleep at once, so news that arrives while the loop works is not lost. One loop sleeps
/// on it at a time; anybody may wake it.
public final class WakeableSleep: Sendable {
    private struct State {
        var isWoken = false
        var sleeper: Task<Void, Never>?
    }
    private let state = Mutex(State())
    private let clock: any WallClock

    public init(clock: any WallClock) { self.clock = clock }

    /// Ends the sleep in progress, or the next one.
    public func wake() {
        state.withLock { state in
            state.isWoken = true
            state.sleeper?.cancel()
        }
    }
    /// Forgets a wake that came before now: what it was about is looked at next.
    public func clear() { state.withLock { $0.isWoken = false } }

    /// Sleeps until `uptime`, or until the wall clock reaches `date` if that comes first. Returns whether `wake` ended the sleep. A cancelled
    /// task returns at once.
    @discardableResult
    public func sleep(untilUptime uptime: TimeInterval, or date: Date? = nil, tolerance: TimeInterval) async -> Bool {
        await sleep(until: date, tolerance) { [clock] in try? await clock.sleep(untilUptime: uptime, tolerance: tolerance) }
    }
    /// The same with a time that runs on while the Mac sleeps (`WallClock.elapsed`).
    @discardableResult
    public func sleep(untilElapsed elapsed: TimeInterval, or date: Date?, tolerance: TimeInterval) async -> Bool {
        await sleep(until: date, tolerance) { [clock] in try? await clock.sleep(untilElapsed: elapsed, tolerance: tolerance) }
    }
    private func sleep(until date: Date?, _ tolerance: TimeInterval, or measured: @escaping @Sendable () async -> Void) async -> Bool {
        let sleeper = state.withLock { state -> Task<Void, Never>? in
            guard !state.isWoken else { return nil }
            let sleeper = Task { [clock] in await Self.wait(on: clock, date, tolerance, or: measured) }
            state.sleeper = sleeper
            return sleeper
        }
        if let sleeper {
            await withTaskCancellationHandler {
                await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
        }
        return state.withLock { state in
            defer { state = State() }
            return state.isWoken
        }
    }

    /// Cancelling the task is how a wake ends it, so a cancelled sleep is no error here.
    private static func wait(
        on clock: any WallClock, _ date: Date?, _ tolerance: TimeInterval, or measured: @escaping @Sendable () async -> Void
    ) async {
        guard let date else { return await measured() }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await clock.sleep(until: date, tolerance: tolerance) }
            group.addTask { await measured() }
            await group.next()
            group.cancelAll()
        }
    }
}
