import Foundation

/// Sleeps until a point on the service clock. Injectable so schedulers can be tested without real time.
/// An implementation must return early (by throwing `CancellationError` or returning) when its task is cancelled.
public protocol ServiceTimer: Sendable {
    func sleep(until deadline: Date) async throws
}

/// Production timer. It sleeps in short chunks and re-reads the clock after each one, so a deadline is still met
/// after the machine sleeps or the wall clock is set forward.
public struct SystemServiceTimer: ServiceTimer {
    private let clock: ServiceClock
    private let chunk: TimeInterval
    public init(clock: @escaping ServiceClock = { Date() }, chunk: TimeInterval = 30) {
        self.clock = clock
        self.chunk = max(chunk, 0.01)
    }
    public func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(clock())
            if remaining <= 0 { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, chunk) * 1_000_000_000))
        }
    }
}

/// Runs `work` at the start and then every `interval` seconds on the service clock until stopped. This is what
/// calls `PolicyCoordinator.expire(at:)` when no RPC arrives, and what flushes batched monitor hides.
public actor ServiceTicker {
    private let interval: TimeInterval
    private let clock: ServiceClock
    private let timer: any ServiceTimer
    private let work: @Sendable (Date) async -> Void
    private var task: Task<Void, Never>?
    public private(set) var tickCount = 0

    public init(
        interval: TimeInterval = 1, clock: @escaping ServiceClock = { Date() }, timer: (any ServiceTimer)? = nil, work: @escaping @Sendable (Date) async -> Void
    ) {
        precondition(interval > 0 && interval.isFinite)
        self.interval = interval
        self.clock = clock
        self.timer = timer ?? SystemServiceTimer(clock: clock)
        self.work = work
    }

    /// Expires prompt deadlines every `interval` seconds, plus any extra periodic work.
    public static func expiry(
        of coordinator: PolicyCoordinator, interval: TimeInterval = 1, clock: @escaping ServiceClock = { Date() },
        timer: (any ServiceTimer)? = nil, also extra: (@Sendable (Date) async -> Void)? = nil
    ) -> ServiceTicker {
        ServiceTicker(interval: interval, clock: clock, timer: timer) { now in
            await coordinator.expire(at: now)
            if let extra { await extra(now) }
        }
    }

    public var isRunning: Bool { task != nil }
    public func start() {
        guard task == nil else { return }
        let clock = clock
        let timer = timer
        let work = work
        let interval = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                let now = clock()
                await work(now)
                await self?.didTick()
                do { try await timer.sleep(until: now.addingTimeInterval(interval)) } catch { return }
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
