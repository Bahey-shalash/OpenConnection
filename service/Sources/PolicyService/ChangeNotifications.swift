import Foundation
import PolicyWire

/// Collects change events from any thread or actor and delivers them, coalesced, to the subscribed connections.
/// `publish` never blocks and never calls back into the caller's actor.
public final class ServiceChangeHub: @unchecked Sendable {
    public typealias Deliver = @Sendable (Data) -> Void
    /// Builds the per-user summary at delivery time. Set once by the host. `nil` sends notifications without state.
    public typealias StateProvider = @Sendable (AgentPrincipal) async -> ChangeState
    private struct Subscriber {
        let principal: AgentPrincipal
        let deliver: Deliver
    }
    private let lock = NSLock()
    private var subscribers: [UUID: Subscriber] = [:]
    private var pending = Set<ChangeKind>()
    private var delivering = false
    private var sequence: UInt64 = 0
    private var stateProvider: StateProvider?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    public init() {}

    public func setStateProvider(_ provider: StateProvider?) {
        lock.lock()
        stateProvider = provider
        lock.unlock()
    }
    public var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return subscribers.count
    }
    /// Notifications sent so far (the last `sequence`).
    public var lastSequence: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return sequence
    }

    @discardableResult
    public func subscribe(principal: AgentPrincipal, deliver: @escaping Deliver) -> UUID {
        let id = UUID()
        lock.lock()
        subscribers[id] = Subscriber(principal: principal, deliver: deliver)
        lock.unlock()
        return id
    }
    public func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    /// The current state for a user, as the reply to a subscription request (sequence 0 = nothing missed).
    public func snapshot(for principal: AgentPrincipal) async -> ChangeNotification {
        let provider = currentProvider()
        return ChangeNotification(sequence: 0, kinds: [], state: await provider?(principal))
    }

    public func publish(_ kinds: Set<ChangeKind>) {
        guard !kinds.isEmpty else { return }
        let start = lock.withLock { () -> Bool in
            pending.formUnion(kinds)
            let start = !delivering && !subscribers.isEmpty
            if start { delivering = true }
            return start
        }
        if start { Task { await self.drain() } }
    }
    public func publish(_ kind: ChangeKind) { publish([kind]) }

    /// Returns when everything published so far has been handed to the subscribers (tests, orderly shutdown).
    public func flush() async {
        while !isIdle() {
            await withCheckedContinuation { continuation in waitForIdle(continuation) }
        }
    }

    private func currentProvider() -> StateProvider? { lock.withLock { stateProvider } }
    private func isIdle() -> Bool { lock.withLock { !delivering && (pending.isEmpty || subscribers.isEmpty) } }
    private func waitForIdle(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = lock.withLock { () -> Bool in
            if !delivering && (pending.isEmpty || subscribers.isEmpty) { return true }
            idleWaiters.append(continuation)
            return false
        }
        if resumeNow { continuation.resume() }
    }
    private struct Batch {
        var kinds: [ChangeKind]
        var sequence: UInt64
        var targets: [Subscriber]
        var provider: StateProvider?
    }
    /// The next batch to deliver, or nil (and the delivering flag cleared, waiters released) when there is none.
    private func nextBatch() -> Batch? {
        let (batch, waiters) = lock.withLock { () -> (Batch?, [CheckedContinuation<Void, Never>]) in
            guard !pending.isEmpty, !subscribers.isEmpty else {
                pending.removeAll()
                delivering = false
                let ready = idleWaiters
                idleWaiters.removeAll()
                return (nil, ready)
            }
            let kinds = pending.sorted()
            pending.removeAll()
            sequence += 1
            return (Batch(kinds: kinds, sequence: sequence, targets: subscribers.values.map { $0 }, provider: stateProvider), [])
        }
        for waiter in waiters { waiter.resume() }
        return batch
    }

    private func drain() async {
        while let batch = nextBatch() {
            var summaries: [AgentPrincipal: ChangeState?] = [:]
            for target in batch.targets {
                if summaries[target.principal] == nil { summaries[target.principal] = .some(await batch.provider?(target.principal)) }
                let state = summaries[target.principal] ?? nil
                if let data = try? WireCoding.encoder.encode(ChangeNotification(sequence: batch.sequence, kinds: batch.kinds, state: state)) {
                    target.deliver(data)
                }
            }
        }
    }
}
