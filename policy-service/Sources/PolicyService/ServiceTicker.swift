import Clocks
import Foundation
import PolicyWire

/// Runs `work` at the start and then when there is something to do: `work` says in how many seconds it is needed again, and new work ends
/// the wait through the alarm. While something waits (a question, a connection to record) that is every `interval` seconds; with nothing
/// going on the loop rests, and a quiet Mac is not woken. This is what calls `PolicyCoordinator.expire(at:)` when no RPC arrives, and what
/// writes the history. The gap between ticks is measured in elapsed time, so a change of the wall clock neither stalls nor races the loop.
public actor ServiceTicker {
    /// The longest the loop rests. An alarm that never came is made up for by then, so this bounds what a mistake elsewhere costs.
    public static let longestRest: TimeInterval = 300

    /// Does what is due at the clock's wall time and returns the seconds until it is needed again: 0 for the next interval, nil when only new
    /// work brings some.
    public typealias Work = @Sendable (Date) async -> TimeInterval?

    private let interval: TimeInterval
    private let clock: any WallClock
    private let alarm: WakeableSleep
    private let work: Work
    private var task: Task<Void, Never>?
    public private(set) var tickCount = 0

    /// - Parameter alarm: whoever brings new work wakes it. The work is then done an interval later, together with what comes meanwhile.
    public init(interval: TimeInterval = 1, clock: any WallClock, alarm: WakeableSleep, work: @escaping Work) {
        precondition(interval > 0 && interval.isFinite)
        self.interval = interval
        self.clock = clock
        self.alarm = alarm
        self.work = work
    }

    /// Expires prompt deadlines, every `interval` seconds while prompts wait, plus any extra periodic work.
    public static func expiry(
        of coordinator: PolicyCoordinator, interval: TimeInterval = 1, clock: any WallClock, alarm: WakeableSleep, also extra: Work? = nil
    ) -> ServiceTicker {
        ServiceTicker(interval: interval, clock: clock, alarm: alarm) { now in
            await coordinator.expire(at: now)
            let due = await extra?(now)
            return await coordinator.pendingCount > 0 ? 0 : due
        }
    }

    public var isRunning: Bool { task != nil }
    public func start() {
        guard task == nil else { return }
        task = Task { [weak self, clock, alarm, work, interval] in
            while !Task.isCancelled {
                // The work looks at everything that is there, so what came before it needs no tick of its own.
                alarm.clear()
                let started = clock.uptime()
                let due = await work(clock.now())
                await self?.didTick()
                await Self.rest(after: started, interval: interval, due: due, clock: clock, alarm: alarm)
            }
        }
    }

    /// Waits for the next tick after one that began at `started`.
    private static func rest(after started: TimeInterval, interval: TimeInterval, due: TimeInterval?, clock: any WallClock, alarm: WakeableSleep) async {
        var next = started + max(interval, min(due ?? longestRest, longestRest))
        if next > started + interval {
            guard await alarm.sleep(untilUptime: next, tolerance: (next - started) / 10) else { return }
            next = min(next, clock.uptime() + interval)
        }
        // Cancelled only by `stop`, which the loop looks at.
        try? await clock.sleep(untilUptime: next)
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
