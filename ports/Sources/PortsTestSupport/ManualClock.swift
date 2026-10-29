import Clocks
import Foundation

/// A clock that moves only when a test moves it. Code that sleeps on it suspends until `advance` passes its deadline, so a
/// test of a one-hour lifetime takes no time and never races the machine.
public final class ManualClock: WallClock, @unchecked Sendable {
    private enum Deadline {
        case wall(Date)
        case uptime(TimeInterval)
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Deadline
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var monotonic: TimeInterval = 0
    private var sleepers: [Sleeper] = []
    private var sleeperWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    public init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = now }

    public func now() -> Date { lock.withLock { current } }
    public func uptime() -> TimeInterval { lock.withLock { monotonic } }

    /// Moves wall time and uptime forward and wakes every sleeper whose deadline has passed.
    public func advance(by seconds: TimeInterval) {
        let woken: [Sleeper] = lock.withLock {
            current = current.addingTimeInterval(seconds)
            monotonic += max(seconds, 0)
            return takeDue()
        }
        for sleeper in woken { sleeper.continuation.resume() }
    }

    /// Sets the wall clock without moving uptime, like a user or the network changing the time. Wall-time sleepers that are now
    /// due wake; uptime sleepers (timeouts) do not notice.
    public func setWallClock(to date: Date) {
        let woken: [Sleeper] = lock.withLock {
            current = date
            return takeDue()
        }
        for sleeper in woken { sleeper.continuation.resume() }
    }

    /// How many tasks are sleeping on this clock.
    public var sleeperCount: Int { lock.withLock { sleepers.count } }

    /// Returns once at least `count` tasks are sleeping, so a test can advance the clock knowing the code is waiting.
    public func waitForSleepers(_ count: Int = 1) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock {
                if sleepers.count >= count { return true }
                sleeperWaiters.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    public func sleep(until deadline: Date) async throws {
        try await sleep(on: .wall(deadline))
    }

    public func sleep(untilUptime deadline: TimeInterval) async throws {
        try await sleep(on: .uptime(deadline))
    }

    private func sleep(on deadline: Deadline) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let (due, ready): (Bool, [CheckedContinuation<Void, Never>]) = lock.withLock {
                    if isDue(deadline) { return (true, []) }
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    let ready = sleeperWaiters.filter { $0.count <= sleepers.count }.map(\.continuation)
                    sleeperWaiters.removeAll { $0.count <= sleepers.count }
                    return (false, ready)
                }
                if due { continuation.resume() }
                for waiter in ready { waiter.resume() }
                // A cancellation that arrived after the check above but before the sleeper was listed found nothing to remove.
                if Task.isCancelled { cancel(id) }
            }
        } onCancel: {
            cancel(id)
        }
    }

    private func cancel(_ id: UUID) {
        let cancelled = lock.withLock { () -> Sleeper? in
            guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
            return sleepers.remove(at: index)
        }
        cancelled?.continuation.resume(throwing: CancellationError())
    }

    /// Removes and returns the due sleepers, earliest first. Call with the lock held.
    private func takeDue() -> [Sleeper] {
        let due = sleepers.filter { isDue($0.deadline) }.sorted { remaining($0.deadline) < remaining($1.deadline) }
        sleepers.removeAll { isDue($0.deadline) }
        return due
    }

    /// Call with the lock held.
    private func isDue(_ deadline: Deadline) -> Bool { remaining(deadline) <= 0 }

    /// Seconds until `deadline` on its own scale. Call with the lock held.
    private func remaining(_ deadline: Deadline) -> TimeInterval {
        switch deadline {
        case .wall(let date): date.timeIntervalSince(current)
        case .uptime(let value): value - monotonic
        }
    }
}
