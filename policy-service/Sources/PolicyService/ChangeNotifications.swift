import Foundation
import PolicyWire
import Synchronization

/// Collects change events from any thread or actor and delivers them, coalesced, to the subscribed connections.
/// `publish` never blocks and never calls back into the caller's actor.
public final class ServiceChangeHub: Sendable {
    public typealias Deliver = @Sendable (Data) -> Void
    /// Builds the per-user summary at delivery time. Set once by the host. `nil` sends notifications without state.
    public typealias StateProvider = @Sendable (AgentPrincipal) async -> ChangeState
    /// Told inside the service about every change, on the thread that published it and before `publish` returns. It must not wait.
    public typealias Observer = @Sendable (Set<ChangeKind>) -> Void
    private struct Subscriber {
        let principal: AgentPrincipal
        let deliver: Deliver
    }
    private struct State {
        var subscribers: [UUID: Subscriber] = [:]
        var pending = Set<ChangeKind>()
        var delivering = false
        var sequence: UInt64 = 0
        var stateProvider: StateProvider?
        var observers: [Observer] = []
        var idleWaiters: [CheckedContinuation<Void, Never>] = []
        var isIdle: Bool { !delivering && (pending.isEmpty || subscribers.isEmpty) }
    }
    private let state = Mutex(State())
    public init() {}

    public func setStateProvider(_ provider: StateProvider?) { state.withLock { $0.stateProvider = provider } }
    /// Adds an observer for the life of the hub.
    public func observe(_ observer: @escaping Observer) { state.withLock { $0.observers.append(observer) } }
    public var subscriberCount: Int { state.withLock { $0.subscribers.count } }
    /// Notifications sent so far (the last `sequence`).
    public var lastSequence: UInt64 { state.withLock { $0.sequence } }

    @discardableResult
    public func subscribe(principal: AgentPrincipal, deliver: @escaping Deliver) -> UUID {
        let id = UUID()
        state.withLock { $0.subscribers[id] = Subscriber(principal: principal, deliver: deliver) }
        return id
    }
    public func unsubscribe(_ id: UUID) { state.withLock { _ = $0.subscribers.removeValue(forKey: id) } }

    /// The current state for a user, as the reply to a subscription request (sequence 0 = nothing missed).
    public func snapshot(for principal: AgentPrincipal) async -> ChangeNotification {
        let provider = state.withLock { $0.stateProvider }
        return ChangeNotification(sequence: 0, kinds: [], state: await provider?(principal))
    }

    public func publish(_ kinds: Set<ChangeKind>) {
        guard !kinds.isEmpty else { return }
        let (start, observers) = state.withLock { state in
            state.pending.formUnion(kinds)
            let start = !state.delivering && !state.subscribers.isEmpty
            if start { state.delivering = true }
            return (start, state.observers)
        }
        for observer in observers { observer(kinds) }
        if start { Task { await self.drain() } }
    }
    public func publish(_ kind: ChangeKind) { publish([kind]) }

    /// Returns when everything published so far has been handed to the subscribers (tests, orderly shutdown).
    public func flush() async {
        while !state.withLock({ $0.isIdle }) {
            await withCheckedContinuation { continuation in waitForIdle(continuation) }
        }
    }

    private func waitForIdle(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = state.withLock { state -> Bool in
            if state.isIdle { return true }
            state.idleWaiters.append(continuation)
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
        let (batch, waiters) = state.withLock { state -> (Batch?, [CheckedContinuation<Void, Never>]) in
            guard !state.pending.isEmpty, !state.subscribers.isEmpty else {
                state.pending.removeAll()
                state.delivering = false
                defer { state.idleWaiters.removeAll() }
                return (nil, state.idleWaiters)
            }
            let kinds = state.pending.sorted()
            state.pending.removeAll()
            state.sequence += 1
            return (Batch(kinds: kinds, sequence: state.sequence, targets: state.subscribers.values.map { $0 }, provider: state.stateProvider), [])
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
