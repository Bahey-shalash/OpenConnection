import Clocks
import Foundation
import Synchronization
import PolicyWire

/// Where batches go. The production sender is the pinned XPC connection to the policy service.
protocol ProcessLifecycleSender: Sendable {
    /// true when the service accepted the batch.
    func send(_ batch: ProcessLifecycleBatch) async -> Bool
}

/// Bounded buffer between the Endpoint Security callback and the service. `submit` never blocks and never allocates beyond the
/// bound: when the service is slow or away the oldest events are dropped and counted, and the next accepted batch tells the
/// service how many were lost (it then knows its exit information may be incomplete and keeps using its SecCode check).
/// A gap in Endpoint Security's own sequence numbers is counted the same way.
final class ProcessLifecycleRelay: Sendable {
    struct Statistics: Equatable { var submitted: UInt64 = 0, sent: UInt64 = 0, dropped: UInt64 = 0, failedBatches: UInt64 = 0, buffered = 0 }
    private struct State {
        var buffer: [ProcessLifecycleEvent] = []
        var droppedPending: UInt64 = 0
        var counters = Statistics()
        var lastSequence: [ProcessLifecycleEvent.Kind: UInt64] = [:]
        var task: Task<Void, Never>?

        mutating func lose(_ count: UInt64) {
            droppedPending += count
            counters.dropped += count
        }
        /// Drops the oldest events beyond `capacity`, counted as lost.
        mutating func trim(to capacity: Int) {
            guard buffer.count > capacity else { return }
            let overflow = buffer.count - capacity
            buffer.removeFirst(overflow)
            lose(UInt64(overflow))
        }
    }
    private let state = Mutex(State())
    private let sender: any ProcessLifecycleSender
    private let capacity: Int
    private let batchSize: Int
    private let interval: TimeInterval
    private let retryInterval: TimeInterval
    private let clock: any WallClock
    /// Ended by an event that arrives while none waits.
    private let arrival: WakeableSleep

    init(
        sender: any ProcessLifecycleSender, capacity: Int = 4096, batchSize: Int = 256, interval: TimeInterval = 0.25, retryInterval: TimeInterval = 2,
        clock: any WallClock = SystemClock()
    ) {
        self.sender = sender
        self.clock = clock
        arrival = WakeableSleep(clock: clock)
        self.capacity = max(1, capacity)
        self.batchSize = min(max(1, batchSize), ProcessLifecycleBatch.maximumEvents)
        self.interval = interval
        self.retryInterval = retryInterval
    }

    var statistics: Statistics {
        state.withLock { state in
            var copy = state.counters
            copy.buffered = state.buffer.count
            return copy
        }
    }

    func submit(_ event: ProcessLifecycleEvent) {
        let isFirst = state.withLock { state in
            let wasEmpty = state.buffer.isEmpty
            state.counters.submitted += 1
            if let sequence = event.sequence {
                if let last = state.lastSequence[event.kind], sequence > last + 1 { state.lose(sequence - last - 1) }
                state.lastSequence[event.kind] = max(sequence, state.lastSequence[event.kind] ?? 0)
            }
            state.buffer.append(event)
            state.trim(to: capacity)
            return wasEmpty
        }
        if isFirst { arrival.wake() }
    }

    /// Sends buffered events batch by batch until the buffer is empty or a batch fails. A failed batch goes back to the front.
    @discardableResult
    func flush() async -> Bool {
        while true {
            let (batch, lostIncluded) = take()
            if batch.events.isEmpty && lostIncluded == 0 { return true }
            if await sender.send(batch) {
                recordSent(batch, lostIncluded: lostIncluded)
            } else {
                requeue(batch)
                return false
            }
        }
    }
    // Synchronous helpers so the lock is never held across an await.
    private func recordSent(_ batch: ProcessLifecycleBatch, lostIncluded: UInt64) {
        state.withLock { state in
            state.counters.sent += UInt64(batch.events.count)
            state.droppedPending -= min(state.droppedPending, lostIncluded)
        }
    }
    private func requeue(_ batch: ProcessLifecycleBatch) {
        state.withLock { state in
            state.counters.failedBatches += 1
            state.buffer.insert(contentsOf: batch.events, at: 0)
            state.trim(to: capacity)
        }
    }
    private func take() -> (ProcessLifecycleBatch, UInt64) {
        state.withLock { state in
            let events = Array(state.buffer.prefix(batchSize))
            state.buffer.removeFirst(events.count)
            return (ProcessLifecycleBatch(events: events, droppedEvents: state.droppedPending), state.droppedPending)
        }
    }

    /// Delivers what is there, then waits for the next event. The pause after a delivery lets the events of a burst travel together, and the
    /// one after a failure gives the service time to come back.
    func start() {
        state.withLock { state in
            guard state.task == nil else { return }
            state.task = Task { [self] in
                while !Task.isCancelled {
                    let delivered = await flush()
                    try? await clock.sleep(for: delivered ? interval : retryInterval)
                    if delivered { await arrival.sleep(untilUptime: .infinity, tolerance: 0) }
                }
            }
        }
    }
    func stop() {
        let running = state.withLock { state -> Task<Void, Never>? in
            defer { state.task = nil }
            return state.task
        }
        running?.cancel()
    }
}
