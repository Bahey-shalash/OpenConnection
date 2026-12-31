import Foundation
import PolicyCore
import PolicyWire
import Synchronization

/// The change and DNS push subscriptions of one agent connection (SRP-SVC-04). Each kind holds at most one subscription: a new
/// one replaces the earlier one under the lock, so concurrent subscribes leave exactly one (BUG-SVC-09). Pushes go to the
/// connection's `AgentChangeReceiver`, held weakly so a hub never keeps a connection alive.
final class AgentPushSubscriptions: Sendable {
    private let ids = Mutex<(changes: UUID?, dns: UUID?, hasEnded: Bool)>((nil, nil, false))
    private let connection: WeakXPCConnection
    let changes: ServiceChangeHub?
    let dns: DNSTelemetryHub?

    init(connection: NSXPCConnection, changes: ServiceChangeHub?, dns: DNSTelemetryHub?) {
        self.connection = WeakXPCConnection(connection)
        self.changes = changes
        self.dns = dns
    }

    /// Subscribes `principal` to change notifications on `hub`, replacing this connection's earlier subscription.
    func subscribeToChanges(on hub: ServiceChangeHub, principal: AgentPrincipal) {
        let box = connection
        ids.withLock { ids in
            guard !ids.hasEnded else { return }
            if let previous = ids.changes { hub.unsubscribe(previous) }
            ids.changes = hub.subscribe(principal: principal) { data in
                guard let connection = box.connection, let receiver = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? AgentChangeReceiver
                else { return }
                receiver.serviceDidChange(payload: data)
            }
        }
    }
    /// Subscribes `principal` to DNS pushes on `hub`, replacing this connection's earlier DNS subscription.
    func subscribeToDNS(on hub: DNSTelemetryHub, principal: AgentPrincipal, interest: DNSSubscription, othersAllowed: Bool, systemAccounts: Bool) {
        let box = connection
        ids.withLock { ids in
            guard !ids.hasEnded else { return }
            if let previous = ids.dns { hub.unsubscribe(previous) }
            ids.dns = hub.subscribe(principal: principal, interest: interest, othersAllowed: othersAllowed, systemAccounts: systemAccounts) { data in
                guard let connection = box.connection, let receiver = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? AgentChangeReceiver
                else { return }
                receiver.dnsDidUpdate?(payload: data)
            }
        }
    }
    func unsubscribeFromChanges() {
        let id = ids.withLock { ids -> UUID? in
            defer { ids.changes = nil }
            return ids.changes
        }
        if let id { changes?.unsubscribe(id) }
    }
    func unsubscribeFromDNS() {
        let id = ids.withLock { ids -> UUID? in
            defer { ids.dns = nil }
            return ids.dns
        }
        if let id { dns?.unsubscribe(id) }
    }
    /// When the connection ends. A subscribe call that is still being answered then subscribes nobody any more.
    func unsubscribeAll() {
        ids.withLock { $0.hasEnded = true }
        unsubscribeFromChanges()
        unsubscribeFromDNS()
    }
}

/// The agent calls that subscribe to pushes and read the DNS dashboard and log (SRP-SVC-04). Without a hub they answer
/// `unavailable` (invariants.md X14).
struct AgentPushCalls: Sendable {
    let authority: AgentAuthority
    let subscriptions: AgentPushSubscriptions

    /// Subscribes to change notifications and answers the current state.
    func subscribeToChanges() async throws -> Data {
        let hub = try available(subscriptions.changes)
        subscriptions.subscribeToChanges(on: hub, principal: authority.principal)
        return try AgentPayload.encode(await hub.snapshot(for: authority.principal))
    }
    func dnsMetrics() async throws -> Data { try AgentPayload.encode(await try available(subscriptions.dns).freshMetrics()) }
    func dnsLog(_ payload: Data, limit: Int) async throws -> Data {
        let hub = try available(subscriptions.dns)
        let filter = try AgentPayload.decode(DNSLogFilter.self, payload)
        let others = await authority.mayShowOthers(filter.includeOtherUsers)
        return try AgentPayload.encode(
            try hub.query(filter, limit: limit, viewer: authority.principal.userID, includeOthers: others, systemAccounts: authority.seesSystemAccounts))
    }
    func subscribeToDNS(_ payload: Data) async throws -> Data {
        let hub = try available(subscriptions.dns)
        let interest = try AgentPayload.decode(DNSSubscription.self, payload)
        guard interest.metrics || interest.log else { throw ServiceReplyError.invalid("Nothing to subscribe to") }
        let others = await authority.mayShowOthers(interest.includeOtherUsers)
        subscriptions.subscribeToDNS(
            on: hub, principal: authority.principal, interest: interest, othersAllowed: others, systemAccounts: authority.seesSystemAccounts)
        return try AgentPayload.encode(DNSSubscriptionReply(metrics: await hub.freshMetrics(), lastLogSequence: hub.lastLogSequence, capacity: hub.capacity))
    }
}
