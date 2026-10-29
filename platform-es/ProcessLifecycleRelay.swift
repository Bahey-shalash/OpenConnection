import Clocks
import Foundation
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
final class ProcessLifecycleRelay: @unchecked Sendable {
    struct Statistics: Equatable { var submitted: UInt64 = 0, sent: UInt64 = 0, dropped: UInt64 = 0, failedBatches: UInt64 = 0, buffered = 0 }
    private let lock = NSLock()
    private var buffer: [ProcessLifecycleEvent] = []
    private var droppedPending: UInt64 = 0
    private var counters = Statistics()
    private var lastSequence: [ProcessLifecycleEvent.Kind: UInt64] = [:]
    private var task: Task<Void, Never>?
    private let sender: any ProcessLifecycleSender
    private let capacity: Int
    private let batchSize: Int
    private let interval: TimeInterval
    private let retryInterval: TimeInterval
    private let clock: any WallClock

    init(
        sender: any ProcessLifecycleSender, capacity: Int = 4096, batchSize: Int = 256, interval: TimeInterval = 0.25, retryInterval: TimeInterval = 2,
        clock: any WallClock = SystemClock()
    ) {
        self.sender = sender
        self.clock = clock
        self.capacity = max(1, capacity)
        self.batchSize = min(max(1, batchSize), ProcessLifecycleBatch.maximumEvents)
        self.interval = interval
        self.retryInterval = retryInterval
    }

    var statistics: Statistics {
        lock.lock()
        defer { lock.unlock() }
        var copy = counters
        copy.buffered = buffer.count
        return copy
    }

    func submit(_ event: ProcessLifecycleEvent) {
        lock.lock()
        defer { lock.unlock() }
        counters.submitted += 1
        if let sequence = event.sequence {
            if let last = lastSequence[event.kind], sequence > last + 1 { lose(sequence - last - 1) }
            lastSequence[event.kind] = max(sequence, lastSequence[event.kind] ?? 0)
        }
        buffer.append(event)
        if buffer.count > capacity {
            let overflow = buffer.count - capacity
            buffer.removeFirst(overflow)
            lose(UInt64(overflow))
        }
    }
    private func lose(_ count: UInt64) {
        droppedPending += count
        counters.dropped += count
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
        lock.lock()
        defer { lock.unlock() }
        counters.sent += UInt64(batch.events.count)
        droppedPending -= min(droppedPending, lostIncluded)
    }
    private func requeue(_ batch: ProcessLifecycleBatch) {
        lock.lock()
        defer { lock.unlock() }
        counters.failedBatches += 1
        buffer.insert(contentsOf: batch.events, at: 0)
        if buffer.count > capacity {
            let overflow = buffer.count - capacity
            buffer.removeFirst(overflow)
            lose(UInt64(overflow))
        }
    }
    private func take() -> (ProcessLifecycleBatch, UInt64) {
        lock.lock()
        defer { lock.unlock() }
        let events = Array(buffer.prefix(batchSize))
        buffer.removeFirst(events.count)
        return (ProcessLifecycleBatch(events: events, droppedEvents: droppedPending), droppedPending)
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard task == nil else { return }
        task = Task { [self] in
            while !Task.isCancelled {
                let delivered = await flush()
                try? await clock.sleep(for: delivered ? interval : retryInterval)
            }
        }
    }
    func stop() {
        lock.lock()
        let running = task
        task = nil
        lock.unlock()
        running?.cancel()
    }
}
