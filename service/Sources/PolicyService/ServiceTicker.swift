import Clocks
import Foundation
import PolicyWire

/// Runs `work` at the start and then every `interval` seconds until stopped. This is what calls
/// `PolicyCoordinator.expire(at:)` when no RPC arrives, and what flushes batched monitor hides. `work` gets the clock's wall
/// time; the gap between ticks is measured in elapsed time, so a change of the wall clock neither stalls nor races the loop.
public actor ServiceTicker {
    private let interval: TimeInterval
    private let clock: any WallClock
    private let work: @Sendable (Date) async -> Void
    private var task: Task<Void, Never>?
    public private(set) var tickCount = 0

    public init(interval: TimeInterval = 1, clock: any WallClock, work: @escaping @Sendable (Date) async -> Void) {
        precondition(interval > 0 && interval.isFinite)
        self.interval = interval
        self.clock = clock
        self.work = work
    }

    /// Expires prompt deadlines every `interval` seconds, plus any extra periodic work.
    public static func expiry(
        of coordinator: PolicyCoordinator, interval: TimeInterval = 1, clock: any WallClock, also extra: (@Sendable (Date) async -> Void)? = nil
    ) -> ServiceTicker {
        ServiceTicker(interval: interval, clock: clock) { now in
            await coordinator.expire(at: now)
            if let extra { await extra(now) }
        }
    }

    public var isRunning: Bool { task != nil }
    public func start() {
        guard task == nil else { return }
        let clock = clock
        let work = work
        let interval = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                let started = clock.uptime()
                await work(clock.now())
                await self?.didTick()
                do { try await clock.sleep(untilUptime: started + interval) } catch { return }
            }
        }
    }
    private func didTick() { tickCount += 1 }
    /// Cancels the loop and waits for a tick in progress to finish.
    public func stop() async {
        let running = task
        task = nil
        running?.cancel()
        await running?.value
    }
}
