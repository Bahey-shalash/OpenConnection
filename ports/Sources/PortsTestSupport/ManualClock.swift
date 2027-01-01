import Clocks
import Foundation

/// A clock that moves only when a test moves it. Code that sleeps on it suspends until `advance` passes its deadline, so a
/// test of a one-hour lifetime takes no time and never races the machine.
public final class ManualClock: WallClock, @unchecked Sendable {
    private enum Deadline {
        case wall(Date)
        case uptime(TimeInterval)
        case elapsed(TimeInterval)
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Deadline
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var monotonic: TimeInterval = 0
    private var asleep: TimeInterval = 0
    private var sleepers: [Sleeper] = []
    private var sleeperWaiters: [(id: UUID, count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    /// The longest real time a test waits for the code. The test goes on then and fails on what it expected next, instead of hanging the run.
    private static let patience: TimeInterval = 60

    public init(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = now }

    public func now() -> Date { lock.withLock { current } }
    public func uptime() -> TimeInterval { lock.withLock { monotonic } }
    public func elapsed() -> TimeInterval { lock.withLock { monotonic + asleep } }

    /// Moves wall time and uptime forward and wakes every sleeper whose deadline has passed.
    public func advance(by seconds: TimeInterval) {
        let woken: [Sleeper] = lock.withLock {
            current = current.addingTimeInterval(seconds)
            monotonic += max(seconds, 0)
            return takeDue()
        }
        for sleeper in woken { sleeper.continuation.resume() }
    }

    /// Lets the Mac sleep for `seconds`: all but uptime goes on, and who is due wakes at the end.
    public func sleepMac(for seconds: TimeInterval) {
        let woken: [Sleeper] = lock.withLock {
            current = current.addingTimeInterval(seconds)
            asleep += max(seconds, 0)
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
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock {
                if sleepers.count >= count { return true }
                sleeperWaiters.append((id, count, continuation))
                return false
            }
            if ready { return continuation.resume() }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.patience) { [weak self] in self?.giveUp(id) }
        }
    }
    private func giveUp(_ id: UUID) {
        let waiter = lock.withLock {
            sleeperWaiters.firstIndex { $0.id == id }.map { sleeperWaiters.remove(at: $0) }
        }
        guard let waiter else { return }
        print("ManualClock: \(waiter.count) sleepers never came; \(sleeperCount) sleep")
        waiter.continuation.resume()
    }

    /// Seconds until the first sleeper wakes by itself; nil while nobody sleeps, or only until told.
    public var secondsUntilNextWake: TimeInterval? {
        lock.withLock { sleepers.map { remaining($0.deadline) }.min() }.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Returns once the next sleeper to wake does so in `seconds` (nil: none does by itself), so a test knows that the code has seen what
    /// the test just did. Like `waitForSleepers` it gives up at some point.
    public func waitForNextWake(in seconds: TimeInterval?) async {
        let end = DispatchTime.now() + Self.patience
        while secondsUntilNextWake != seconds, !Task.isCancelled {
            guard DispatchTime.now() < end else {
                print("ManualClock: the next wake never was in \(String(describing: seconds)) s, but in \(String(describing: secondsUntilNextWake))")
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Lets `seconds` pass with nothing else going on and returns how often somebody woke, which is what a quiet Mac pays for. Sleeps that end
    /// at the same moment are one wake. Everybody who wakes has to go to sleep again, as the loops of a service do.
    public func passQuietly(_ seconds: TimeInterval) async -> Int {
        let sleeping = sleeperCount
        var left = seconds
        var wakes = 0
        while let next = secondsUntilNextWake, next <= left {
            advance(by: next)
            left -= next
            wakes += 1
            await waitForSleepers(sleeping)
        }
        advance(by: left)
        return wakes
    }

    /// The tolerance changes nothing here: a test's clock wakes a sleeper at its deadline.
    public func sleep(until deadline: Date, tolerance: TimeInterval) async throws {
        try await sleep(on: .wall(deadline))
    }

    public func sleep(untilUptime deadline: TimeInterval, tolerance: TimeInterval) async throws {
        try await sleep(on: .uptime(deadline))
    }

    public func sleep(untilElapsed deadline: TimeInterval, tolerance: TimeInterval) async throws {
        try await sleep(on: .elapsed(deadline))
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
        case .elapsed(let value): value - monotonic - asleep
        }
    }
}
