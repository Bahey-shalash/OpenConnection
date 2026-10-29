import Foundation
import Security
import PolicyCore
import ConnectionHistory
import PolicyWire

/// Bounds already-admitted asynchronous endpoint operations during listener shutdown.
final class ListenerOperationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var closing = false
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func begin() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closing else { return false }
        active += 1
        return true
    }
    func end() {
        lock.lock()
        active -= 1
        let ready = active == 0 ? waiters : []
        if active == 0 { waiters.removeAll() }
        lock.unlock()
        for continuation in ready { continuation.resume() }
    }
    func closeAndWait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            closing = true
            if active == 0 {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

/// Weak holder so the change hub never keeps a connection alive.
private final class ConnectionBox: @unchecked Sendable {
    weak var connection: NSXPCConnection?
    init(_ connection: NSXPCConnection) { self.connection = connection }
}

/// Per-connection object. It exposes no flow injection, and no history or prompts of other users.
private final class AgentEndpoint: NSObject, AgentRPC, @unchecked Sendable {
    let coordinator: PolicyCoordinator
    let binding: ConnectionBinding
    var principal: AgentPrincipal { binding.principal }
    /// Decided once, when the connection was accepted (`ConfigurationWriters`).
    let actor: ConfigurationActor
    let historyStore: ConnectionHistoryStore?
    let configurationService: ConfigurationService?
    let traffic: TrafficStatsHub?
    let subscriptionManager: (any SubscriptionManaging)?
    let changes: ServiceChangeHub?
    let dns: DNSTelemetryHub?
    let connectionBox: ConnectionBox
    let operations = ListenerOperationGate()
    private let subscriptionLock = NSLock()
    private var subscriptionID: UUID?
    private var dnsSubscriptionID: UUID?
    init(
        coordinator: PolicyCoordinator, binding: ConnectionBinding, actor: ConfigurationActor, history: ConnectionHistoryStore?,
        configuration: ConfigurationService?, traffic: TrafficStatsHub?, subscriptions: (any SubscriptionManaging)?, changes: ServiceChangeHub?,
        dns: DNSTelemetryHub?, connection: NSXPCConnection
    ) {
        self.dns = dns
        self.coordinator = coordinator
        self.binding = binding
        self.actor = actor
        self.historyStore = history
        self.configurationService = configuration
        self.traffic = traffic
        self.subscriptionManager = subscriptions
        self.changes = changes
        self.connectionBox = ConnectionBox(connection)
    }
    /// The table's answer for this caller against the enforced settings; the defaults when the host runs no configuration service.
    /// The endpoint asks it for the operations it performs itself (subscriptions, log levels), after the subsystem is found, so a
    /// missing subsystem still answers `unavailable` (invariants.md X14). The configuration service checks its own operations under
    /// its lock, after the revision check (X18), and other users' rows go through `mayShowOthers`.
    private func authorize(_ operation: AgentOperation) async throws {
        if let configurationService {
            try await configurationService.authorize(operation, as: actor)
        } else {
            try RequestAuthorizer(settings: ServiceSettings()).authorize(operation, as: actor)
        }
    }
    /// Common shape of the new RPCs: connection check, shutdown gate, payload bound, then work.
    private func run(
        _ operation: AgentOperation, _ reply: @escaping @Sendable (Data?, String?) -> Void, payload: Data? = nil,
        _ body: @escaping @Sendable () async throws -> Data
    ) {
        guard binding.holdsForCurrentMessage(), operations.begin() else {
            Log.notice(.ipc, "Agent request refused: connection context changed or service stopping")
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard (payload?.count ?? 0) <= ConfigurationWire.maximumRequestBytes else {
            operations.end()
            reply(nil, ServiceReplyError.invalid("Payload too large").wire)
            return
        }
        Task {
            defer { operations.end() }
            do { reply(try await body(), nil) } catch {
                let wire = ServiceReplyError.wire(for: error)
                Log.info(.ipc, "Agent request \(operation.rawValue) failed: \(wire.split(separator: ":").first.map(String.init) ?? "error")")
                reply(nil, wire)
            }
        }
    }
    func unsubscribe() {
        let id = subscriptionLock.withLock { () -> UUID? in
            defer { subscriptionID = nil }
            return subscriptionID
        }
        if let id { changes?.unsubscribe(id) }
    }
    func unsubscribeAll() {
        unsubscribe()
        unsubscribeDNS()
    }
    func unsubscribeDNS() {
        let id = subscriptionLock.withLock { () -> UUID? in
            defer { dnsSubscriptionID = nil }
            return dnsSubscriptionID
        }
        if let id { dns?.unsubscribe(id) }
    }
    private func decode<T: Decodable>(_ type: T.Type, _ payload: Data) throws -> T {
        do { return try WireCoding.decoder.decode(type, from: payload) } catch { throw ServiceReplyError.invalid("Malformed request") }
    }
    private func requireConfiguration() throws -> ConfigurationService {
        guard let configurationService else { throw ServiceReplyError.unavailable }
        return configurationService
    }
    private func requireTraffic() throws -> TrafficStatsHub {
        guard let traffic else { throw ServiceReplyError.unavailable }
        return traffic
    }
    func respondWithRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.respondWithRule, reply, payload: payload) { [self] in
            let request = try decode(PromptReply.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().respond(request, principal: principal, as: actor))
        }
    }
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.configurationRevisions, reply) { [self] in try WireCoding.encoder.encode(await requireConfiguration().revisions()) }
    }
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.configuration, reply) { [self] in
            try WireCoding.encoder.encode(await requireConfiguration().snapshot(includeBlocklistRules: includeBlocklistRules))
        }
    }
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.updateConfiguration, reply, payload: payload) { [self] in
            let change = try decode(ConfigurationChange.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().apply(change, as: actor))
        }
    }
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.settings, reply) { [self] in
            var snapshot = try await requireConfiguration().settings()
            snapshot.callerIsWriter = actor.isAdministrator
            return try WireCoding.encoder.encode(snapshot)
        }
    }
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.updateSettings, reply, payload: payload) { [self] in
            let change = try decode(SettingsChange.self, payload)
            let service = try requireConfiguration()
            _ = try await service.updateSettings(change, as: actor)
            return try WireCoding.encoder.encode(await service.revisions())
        }
    }
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficTop, reply, payload: payload) { [self] in
            try WireCoding.encoder.encode(try await requireTraffic().top(userID: principal.userID, try decode(TrafficTopQuery.self, payload)))
        }
    }
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficSeries, reply, payload: payload) { [self] in
            try WireCoding.encoder.encode(try await requireTraffic().series(userID: principal.userID, try decode(TrafficSeriesQuery.self, payload)))
        }
    }
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficConnections, reply, payload: payload) { [self] in
            let query = try decode(TrafficConnectionsQuery.self, payload)
            let others = await mayShowOthers(query.includeOtherUsers)
            return try WireCoding.encoder.encode(try await requireTraffic().connections(viewer: principal.userID, includeOtherUsers: others, query))
        }
    }
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficOverview, reply) { [self] in try WireCoding.encoder.encode(try await requireTraffic().overview(userID: principal.userID)) }
    }
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.ruleUsage, reply) { [self] in
            // Every user's counts under the same rule as other users' connections (SRP-SVC-06).
            try WireCoding.encoder.encode(try await requireTraffic().ruleUsage(userID: await mayShowOthers(true) ? nil : principal.userID))
        }
    }
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.hideConnections, reply, payload: payload) { [self] in
            let request = try decode(HideRequest.self, payload)
            guard request.flowIDs.count <= 10_000, request.flowIDs.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
                throw ServiceReplyError.invalid("Flow IDs must be canonical UUIDs")
            }
            let viewer = principal.userID
            var inTraffic = 0
            var inHistory = 0
            if let traffic { inTraffic = try await traffic.hide(userID: viewer, flowIDs: request.flowIDs) }
            if let historyStore { for id in request.flowIDs { if (try? await historyStore.hide(flowID: id, userID: viewer)) != nil { inHistory += 1 } } }
            return try WireCoding.encoder.encode(HideResult(hiddenInTraffic: inTraffic, hiddenInHistory: inHistory))
        }
    }
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.cancelPrompt, reply, payload: payload) { [self] in
            let request = try decode(PromptCancelRequest.self, payload)
            let tokens = try await coordinator.cancelPrompt(
                token: request.token, principal: principal, includeOtherTerminatedOfSameExecutable: request.includeOtherTerminatedOfSameExecutable)
            return try WireCoding.encoder.encode(PromptCancelResult(cancelled: tokens))
        }
    }
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.cancelTerminatedPrompts, reply) { [self] in
            try WireCoding.encoder.encode(PromptCancelResult(cancelled: try await coordinator.cancelTerminatedPrompts(principal: principal)))
        }
    }
    private func requireSubscriptions() throws -> any SubscriptionManaging {
        guard let subscriptionManager else { throw ServiceReplyError.unavailable }
        return subscriptionManager
    }
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.subscriptions, reply) { [self] in try WireCoding.encoder.encode(try await requireSubscriptions().list()) }
    }
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.addSubscription, reply, payload: payload) { [self] in
            let descriptor = try decode(SubscriptionDescriptor.self, payload)
            let manager = try requireSubscriptions()
            try await authorize(.addSubscription)
            return try WireCoding.encoder.encode(try await manager.add(descriptor))
        }
    }
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.removeSubscription, reply, payload: payload) { [self] in
            let request = try decode(SubscriptionRemoval.self, payload)
            let manager = try requireSubscriptions()
            let service = try requireConfiguration()
            try await authorize(.removeSubscription)
            try await manager.remove(id: request.id, deleteRules: request.deleteRules)
            return try WireCoding.encoder.encode(await service.revisions())
        }
    }
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.setSubscriptionActive, reply, payload: payload) { [self] in
            let request = try decode(SubscriptionActivation.self, payload)
            let manager = try requireSubscriptions()
            try await authorize(.setSubscriptionActive)
            return try WireCoding.encoder.encode(try await manager.setActive(id: request.id, active: request.active))
        }
    }
    func setSubscriptionSchedule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.setSubscriptionSchedule, reply, payload: payload) { [self] in
            let request = try decode(SubscriptionScheduleChange.self, payload)
            let manager = try requireSubscriptions()
            try await authorize(.setSubscriptionSchedule)
            return try WireCoding.encoder.encode(try await manager.setInterval(id: request.id, seconds: request.updateIntervalSeconds))
        }
    }
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.updateSubscription, reply, payload: payload) { [self] in
            let request = try decode(SubscriptionUpdateRequest.self, payload)
            let manager = try requireSubscriptions()
            try await authorize(.updateSubscription)
            return try WireCoding.encoder.encode(try await manager.update(id: request.id, force: request.force))
        }
    }
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.activeProfile, reply) { [self] in try WireCoding.encoder.encode(await requireConfiguration().activeProfileState()) }
    }
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.setActiveProfile, reply, payload: payload) { [self] in
            let change = try decode(ActiveProfileChange.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().setActiveProfile(change.profileID, as: actor))
        }
    }
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.networkStatus, reply) { [self] in try WireCoding.encoder.encode(await requireConfiguration().networkStatus()) }
    }
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.filterVerification, reply) { [self] in try WireCoding.encoder.encode(try requireConfiguration().filterVerifier.status()) }
    }
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.subscribeToChanges, reply) { [self] in
            guard let changes else { throw ServiceReplyError.unavailable }
            let box = connectionBox
            // The earlier subscription is replaced under the lock, so concurrent subscribes leave exactly one (BUG-SVC-09).
            subscriptionLock.withLock {
                if let previous = subscriptionID { changes.unsubscribe(previous) }
                subscriptionID = changes.subscribe(principal: principal) { data in
                    guard let connection = box.connection, let receiver = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? AgentChangeReceiver
                    else { return }
                    receiver.serviceDidChange(payload: data)
                }
            }
            return try WireCoding.encoder.encode(await changes.snapshot(for: principal))
        }
    }
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficStatus, reply) { [self] in try WireCoding.encoder.encode(await requireTraffic().status()) }
    }
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.codeRequirements, reply) { [self] in
            guard coordinator.identityGuard != nil else { throw ServiceReplyError.unavailable }
            return try WireCoding.encoder.encode(await requireConfiguration().codeRequirements())
        }
    }
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.resolveIdentityChange, reply, payload: payload) { [self] in
            let request = try decode(IdentityChangeReply.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().resolveIdentityChange(request, principal: principal, as: actor))
        }
    }
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.removeCodeRequirement, reply, payload: payload) { [self] in
            let request = try decode(CodeRequirementRemoval.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().removeCodeRequirement(key: request.key, as: actor))
        }
    }
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.recryptConfiguration, reply, payload: payload) { [self] in
            let request = try decode(RecryptRequest.self, payload)
            return try WireCoding.encoder.encode(try await requireConfiguration().recrypt(request, as: actor))
        }
    }
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.logCategories, reply) { [self] in
            try await authorize(.logCategories)
            return try WireCoding.encoder.encode(ServiceLog.shared.categories())
        }
    }
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.setLogCategory, reply, payload: payload) { [self] in
            try await authorize(.setLogCategory)
            let change = try decode(LogCategoryChange.self, payload)
            let state = try ServiceLog.shared.apply(change)
            Log.notice(.ipc, "Log category changed", detail: "\(change.name)=\(change.level.rawValue)")
            return try WireCoding.encoder.encode(state)
        }
    }
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(false)
            return
        }
        unsubscribe()
        reply(true)
    }

    // MARK: DNS dashboard and log, world map

    private func requireDNS() throws -> DNSTelemetryHub {
        guard let dns else { throw ServiceReplyError.unavailable }
        return dns
    }
    /// Other users' connections, DNS entries and rule counts: only when asked for, and only as `RequestAuthorizer.mayShowOtherUsers`
    /// allows (a writer, while "Hide my connections from other users" is off). Never without a configuration service.
    private func mayShowOthers(_ requested: Bool?) async -> Bool {
        guard requested == true, let configurationService else { return false }
        return await configurationService.mayShowOtherUsers(as: actor)
    }
    func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.dnsMetrics, reply) { [self] in try WireCoding.encoder.encode(try requireDNS().metricsSnapshot()) }
    }
    func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.dnsLog, reply, payload: payload) { [self] in
            let hub = try requireDNS()
            let filter = try decode(DNSLogFilter.self, payload)
            let others = await mayShowOthers(filter.includeOtherUsers)
            return try WireCoding.encoder.encode(try hub.query(filter, limit: limit, viewer: principal.userID, includeOthers: others))
        }
    }
    func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.subscribeToDNS, reply, payload: payload) { [self] in
            let hub = try requireDNS()
            let interest = try decode(DNSSubscription.self, payload)
            guard interest.metrics || interest.log else { throw ServiceReplyError.invalid("Nothing to subscribe to") }
            let others = await mayShowOthers(interest.includeOtherUsers)
            let box = connectionBox
            // Replaced under the lock, like the change subscription (BUG-SVC-09).
            subscriptionLock.withLock {
                if let previous = dnsSubscriptionID { hub.unsubscribe(previous) }
                dnsSubscriptionID = hub.subscribe(principal: principal, interest: interest, othersAllowed: others) { data in
                    guard let connection = box.connection, let receiver = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? AgentChangeReceiver
                    else { return }
                    receiver.dnsDidUpdate?(payload: data)
                }
            }
            return try WireCoding.encoder.encode(
                DNSSubscriptionReply(metrics: hub.metricsSnapshot(), lastLogSequence: hub.lastLogSequence, capacity: hub.capacity))
        }
    }
    func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(false)
            return
        }
        unsubscribeDNS()
        reply(true)
    }
    func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(.trafficGeoSummary, reply, payload: payload) { [self] in
            let query = try decode(TrafficGeoSummaryQuery.self, payload)
            let others = await mayShowOthers(query.includeOtherUsers)
            return try WireCoding.encoder.encode(try await requireTraffic().geoSummary(viewer: principal.userID, includeOtherUsers: others, query))
        }
    }
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage(), let historyStore, operations.begin() else {
            reply(nil, "History unavailable")
            return
        }
        Task {
            defer { operations.end() }
            do { reply(try WireCoding.encoder.encode(await historyStore.snapshot(viewerUID: principal.userID)), nil) } catch {
                reply(nil, "History read failed")
            }
        }
    }
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage(), historyStore != nil || traffic != nil, let id = UUID(uuidString: flowID), id.uuidString == flowID,
            operations.begin()
        else {
            reply(false)
            return
        }
        Task {
            defer { operations.end() }
            var hidden = false
            if let historyStore { hidden = (try? await historyStore.hide(flowID: flowID, userID: principal.userID)) != nil }
            if let traffic, ((try? await traffic.hide(userID: principal.userID, flowIDs: [flowID])) ?? 0) > 0 { hidden = true }
            reply(hidden)
        }
    }
    func prompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage(), operations.begin() else {
            reply(nil, "Unauthorized peer context")
            return
        }
        Task {
            defer { operations.end() }
            let prompts = await coordinator.outstandingPrompts(for: principal)
            do { reply(try WireCoding.encoder.encode(prompts), nil) } catch { reply(nil, "Response encoding failed") }
        }
    }
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard binding.holdsForCurrentMessage() else {
            reply(nil, "Unauthorized peer context")
            return
        }
        guard let token = UUID(uuidString: token), let action = Action(rawValue: action), action != .ask, operations.begin() else {
            reply(nil, "Invalid response")
            return
        }
        Task {
            defer { operations.end() }
            do {
                let result = try await coordinator.respond(token: token, action: action, principal: principal)
                reply(try WireCoding.encoder.encode(result), nil)
            } catch { reply(nil, "Response rejected") }
        }
    }
}

/// Configures an XPC listener with mandatory per-message code identity checks before activation.
/// Passing an anonymous listener permits local transport tests without launchd or system changes.
public final class AuthenticatedAgentListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public let listener: NSXPCListener
    private let connections: PinnedConnections<ListenerOperationGate>
    private let coordinator: PolicyCoordinator
    private let history: ConnectionHistoryStore?
    private let configuration: ConfigurationService?
    private let traffic: TrafficStatsHub?
    private let writers: ConfigurationWriters
    private let subscriptions: (any SubscriptionManaging)?
    private let changes: ServiceChangeHub?
    private let dns: DNSTelemetryHub?
    private let classifier: any ClientOriginClassifying
    /// - Parameter writers: who may change the configuration and settings, store a rule for everyone with a reply, or see other
    ///   users' rows (owner decision 2): the users the daemon settings list, or the members of the `admin` group when they list none.
    ///   Everyone else whose connection passed the code pin may read and answer and cancel their own prompts. Decided once per
    ///   connection, when it is accepted.
    /// - Parameter subscriptions: the host's subscription manager; without one the subscription calls answer `unavailable`.
    /// - Parameter changes: the hub that feeds `AgentChangeReceiver`; without one `subscribeToChanges` answers `unavailable`.
    /// - Parameter originClassifier: decides once per connection whether the client runs under a terminal or a scripting host.
    public init(
        listener: NSXPCListener, pin: PeerCodePin, coordinator: PolicyCoordinator, history: ConnectionHistoryStore? = nil,
        configuration: ConfigurationService? = nil, traffic: TrafficStatsHub? = nil, writers: ConfigurationWriters,
        subscriptions: (any SubscriptionManaging)? = nil, changes: ServiceChangeHub? = nil,
        originClassifier: any ClientOriginClassifying = ProcessAncestryClassifier(),
        dnsTelemetry: DNSTelemetryHub? = nil
    ) {
        self.dns = dnsTelemetry
        self.listener = listener
        self.connections = PinnedConnections(role: .agent, pin: pin)
        self.coordinator = coordinator
        self.history = history
        self.configuration = configuration
        self.traffic = traffic
        self.writers = writers
        self.subscriptions = subscriptions
        self.changes = changes
        self.classifier = originClassifier
        super.init()
        listener.delegate = self
    }
    public func activate() { connections.activate(listener) }
    /// Initiates shutdown. Use awaited stop() before a final persistent history checkpoint.
    public func invalidate() {
        for gate in connections.beginShutdown(listener) { Task { await gate.closeAndWait() } }
    }
    public func stop() async {
        for gate in connections.beginShutdown(listener) { await gate.closeAndWait() }
    }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let binding = ConnectionBinding(connection)
        let actor = ConfigurationActor(
            userID: binding.userID, isAdministrator: writers.includes(binding.userID), origin: classifier.origin(ofProcess: connection.processIdentifier))
        let endpoint = AgentEndpoint(
            coordinator: coordinator, binding: binding, actor: actor, history: history, configuration: configuration, traffic: traffic,
            subscriptions: subscriptions, changes: changes, dns: dns, connection: connection)
        let gate = endpoint.operations
        return connections.accept(connection, exported: endpoint, entry: gate, invalidated: { endpoint.unsubscribeAll() }, ended: { await gate.closeAndWait() })
    }
}
