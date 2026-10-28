import Foundation
import Security
import PolicyCore
import ConnectionHistory

public enum PeerPinError: Error { case invalidIdentifier, invalidHash, invalidRequirement(OSStatus) }

/// Pins an installed product identity. Arbitrary requirement strings are not accepted from clients.
public struct PeerCodePin: Sendable {
    public let requirement: String
    public static func developer(team: String, bundleIdentifier: String) throws -> Self {
        try developer(team: team, bundleIdentifiers: [bundleIdentifier])
    }
    /// One team, several products of it (the app and the command line tool shipped inside it). Each identifier is matched exactly.
    public static func developer(team: String, bundleIdentifiers: [String]) throws -> Self {
        let teamBytes = Array(team.utf8)
        guard teamBytes.count == 10, teamBytes.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }), !bundleIdentifiers.isEmpty,
            bundleIdentifiers.allSatisfy({
                !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) })
            })
        else { throw PeerPinError.invalidIdentifier }
        let identifiers = bundleIdentifiers.map { "identifier \"\($0)\"" }
        let clause = identifiers.count == 1 ? identifiers[0] : "(" + identifiers.joined(separator: " or ") + ")"
        return try Self(validating: "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and \(clause)")
    }
    /// Exact executable pin, useful for self-contained development transport tests.
    /// Production install/update must replace pins atomically with authenticated installation state.
    public static func codeDirectoryHash(_ hash: Data) throws -> Self {
        guard hash.count == 20 else { throw PeerPinError.invalidHash }
        return try Self(validating: "cdhash H\"\(hash.map { String(format: "%02x", $0) }.joined())\"")
    }
    private init(validating value: String) throws {
        var parsed: SecRequirement?
        let status = SecRequirementCreateWithString(value as CFString, SecCSFlags(), &parsed)
        guard status == errSecSuccess, parsed != nil else { throw PeerPinError.invalidRequirement(status) }
        requirement = value
    }
}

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

@objc public protocol AgentRPC {
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func prompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026. All payloads are JSON (`ConfigurationWire` coders); failures come back in the
    // String slot as `ServiceReplyError` wire codes. Reads need the pinned agent connection; writes also need the
    // configured writer user (see `AuthenticatedAgentListener.configurationWriters`).

    /// `PromptReply` -> `PromptReplyResult`. With a rule: validated, stored, then the answer is applied.
    func respondWithRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ConfigurationRevisions` (cheap to poll for changes).
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ConfigurationSnapshot`. With `includeBlocklistRules` false, blocklist group entries are left out.
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `ConfigurationChange` -> `ConfigurationChangeResult`.
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `SettingsSnapshot`.
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SettingsChange` -> `ConfigurationRevisions`.
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficTopQuery` -> `[TrafficRank]` (the caller's own traffic only).
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficSeriesQuery` -> `[TrafficSeriesPoint]`.
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `TrafficConnectionsQuery` -> `[TrafficConnectionRow]`.
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `TrafficOverview`.
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[RuleUsageEntry]` for all rules: merged over users for an administrator, the caller's own usage for a standard user.
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `HideRequest` -> `HideResult`. Hides the caller's own connections in the monitor statistics and the history.
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 28 October 2026.

    /// `PromptCancelRequest` -> `PromptCancelResult`. Cancels one waiting prompt whose process the service has seen end
    /// (vendor action 3), optionally with the user's other ended prompts of the same executable. A prompt of a running
    /// process is refused with `invalid:process-running`. Needs no writer rights: it stores nothing.
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `PromptCancelResult`. Cancels every waiting prompt of the caller whose process has ended.
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[SubscriptionInfo]` (all subscriptions with their status). `unavailable` when the host has no scheduler.
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionDescriptor` -> `SubscriptionInfo`. A write: needs an administrator, or "Allow Global Rule Editing".
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionRemoval` -> `ConfigurationRevisions` (after the optional rule deletion).
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionActivation` -> `SubscriptionInfo`. Enable or disable the schedule.
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `SubscriptionUpdateRequest` -> `SubscriptionUpdateResult`. Update now.
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `ActiveProfileState` (saved across restarts).
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `ActiveProfileChange` -> `ActiveProfileState`.
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `NetworkStatus` (the last network seen by discovery and what it did).
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `FilterVerificationStatus`.
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Registers this connection for `AgentChangeReceiver.serviceDidChange`. The client must export an `AgentChangeReceiver`
    /// object on the same connection. Replies with the current `ChangeNotification` (sequence 0).
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// -> `TrafficStoreStatus`: "ok", "rollback-detected" (an older copy of the statistics was restored; queries answer
    /// `invalid:statistics-rollback-detected` and recording is paused) or "unavailable".
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026 (application change protection, re-encryption, logging).

    /// -> `[CodeRequirementRecord]`: the requirements stored for executables. `unavailable` without an identity guard.
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `IdentityChangeReply` -> `IdentityChangeResult`. Answers the code-signature issue sub-panel of a prompt whose `identityChange`
    /// is set: accept the modification, deny any connection, or disable the identity check. Cancel needs no call.
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `CodeRequirementRemoval` -> `[CodeRequirementRecord]` (the remaining ones). Administrator.
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `RecryptRequest` -> `RecryptResult`. Administrator only.
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// -> `[LogCategoryInfo]`. Administrator only.
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `LogCategoryChange` -> `[LogCategoryInfo]` (the new state). Administrator only. Unknown names answer `invalid:Unknown log category`.
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 27 October 2026 (DNS dashboard and log, world map). `@objc optional`, so existing conformers (test fakes) keep compiling; the
    // service implements all of them. Clients call them as `proxy.dnsMetrics?(...)`.

    /// -> `DNSMetricsSnapshot`: the latest metrics the DNS proxy reported (the dashboard cards).
    @objc optional func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `DNSLogFilter` -> `DNSLogResult`; `limit` 1...1000. Entries of other users are left out unless the caller is an administrator,
    /// asked for them, and "Hide my connections from other users" is off. A call also keeps log production on for two minutes.
    @objc optional func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// `DNSSubscription` -> `DNSSubscriptionReply`. Registers this connection for `AgentChangeReceiver.dnsDidUpdate`. Log entries are
    /// only produced while some client is subscribed to the log (or recently asked); nothing is stored beyond the in-memory ring.
    @objc optional func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    @objc optional func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// `TrafficGeoSummaryQuery` -> `TrafficGeoSummary`: connections and bytes per country or place over a window, for the world map.
    @objc optional func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)

    // Added 28 October 2026, optional for the same reason.

    /// `SubscriptionScheduleChange` -> `SubscriptionInfo`. Change how often the list is fetched (0: only when asked). A write, like
    /// `setSubscriptionActive`.
    @objc optional func setSubscriptionSchedule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// Weak holder so the change hub never keeps a connection alive.
private final class ConnectionBox: @unchecked Sendable {
    weak var connection: NSXPCConnection?
    init(_ connection: NSXPCConnection) { self.connection = connection }
}

/// Per-connection object. It exposes no flow injection, and no history or prompts of other users.
private final class AgentEndpoint: NSObject, AgentRPC, @unchecked Sendable {
    let coordinator: PolicyCoordinator
    let principal: AgentPrincipal
    let historyStore: ConnectionHistoryStore?
    let configurationService: ConfigurationService?
    let traffic: TrafficStatsHub?
    let writers: Set<UInt32>?
    let subscriptionManager: (any SubscriptionManaging)?
    let changes: ServiceChangeHub?
    let dns: DNSTelemetryHub?
    let origin: ClientOrigin
    let connectionBox: ConnectionBox
    let operations = ListenerOperationGate()
    private let subscriptionLock = NSLock()
    private var subscriptionID: UUID?
    private var dnsSubscriptionID: UUID?
    init(
        coordinator: PolicyCoordinator, principal: AgentPrincipal, history: ConnectionHistoryStore?, configuration: ConfigurationService? = nil,
        traffic: TrafficStatsHub? = nil,
        writers: Set<UInt32>? = nil, subscriptions: (any SubscriptionManaging)? = nil, changes: ServiceChangeHub? = nil, dns: DNSTelemetryHub? = nil,
        origin: ClientOrigin = .direct, connection: NSXPCConnection
    ) {
        self.dns = dns
        self.coordinator = coordinator
        self.principal = principal
        self.historyStore = history
        self.configurationService = configuration
        self.traffic = traffic
        self.writers = writers
        self.subscriptionManager = subscriptions
        self.changes = changes
        self.origin = origin
        self.connectionBox = ConnectionBox(connection)
    }
    /// An administrator is a listed writer, or any pinned user when the host listed none. Setting-based rules live in
    /// `ConfigurationService`, which receives this actor with every write.
    private var actor: ConfigurationActor {
        ConfigurationActor(userID: principal.userID, isAdministrator: writers?.contains(principal.userID) ?? true, origin: origin)
    }
    /// Common shape of the new RPCs: connection check, shutdown gate, payload bound, then work. Authorization of
    /// writes happens inside the service, against the saved settings.
    private func run(
        _ reply: @escaping @Sendable (Data?, String?) -> Void, payload: Data? = nil,
        _ body: @escaping @Sendable () async throws -> Data
    ) {
        guard messageIsBound(), operations.begin() else {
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
                Log.info(.ipc, "Agent request failed: \(wire.split(separator: ":").first.map(String.init) ?? "error")")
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
        do { return try ConfigurationWire.decoder.decode(type, from: payload) } catch { throw ServiceReplyError.invalid("Malformed request") }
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
        // A reply that stores a rule changes the configuration, so the service authorizes it; a bare answer needs nothing.
        run(reply, payload: payload) { [self] in
            let request = try decode(PromptReply.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().respond(request, principal: principal, as: actor))
        }
    }
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireConfiguration().revisions()) }
    }
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireConfiguration().snapshot(includeBlocklistRules: includeBlocklistRules)) }
    }
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let change = try decode(ConfigurationChange.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().apply(change, as: actor))
        }
    }
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireConfiguration().settings()) }
    }
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let change = try decode(SettingsChange.self, payload)
            let service = try requireConfiguration()
            _ = try await service.updateSettings(change, as: actor)
            return try ConfigurationWire.encoder.encode(await service.revisions())
        }
    }
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            try ConfigurationWire.encoder.encode(try await requireTraffic().top(userID: principal.userID, try decode(TrafficTopQuery.self, payload)))
        }
    }
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            try ConfigurationWire.encoder.encode(try await requireTraffic().series(userID: principal.userID, try decode(TrafficSeriesQuery.self, payload)))
        }
    }
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let query = try decode(TrafficConnectionsQuery.self, payload)
            // Other users' connections: an administrator only, and only while "Hide my connections from other users" is off.
            var others = false
            if query.includeOtherUsers == true, actor.isAdministrator, let configurationService {
                others = !(await configurationService.enforcedSettings().hideConnectionsFromOtherUsers)
            }
            return try ConfigurationWire.encoder.encode(try await requireTraffic().connections(viewer: principal.userID, includeOtherUsers: others, query))
        }
    }
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(try await requireTraffic().overview(userID: principal.userID)) }
    }
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in
            try ConfigurationWire.encoder.encode(try await requireTraffic().ruleUsage(userID: actor.isAdministrator ? nil : principal.userID))
        }
    }
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(HideRequest.self, payload)
            guard request.flowIDs.count <= 10_000, request.flowIDs.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
                throw ServiceReplyError.invalid("Flow IDs must be canonical UUIDs")
            }
            let viewer = principal.userID
            var inTraffic = 0
            var inHistory = 0
            if let traffic { inTraffic = try await traffic.hide(userID: viewer, flowIDs: request.flowIDs) }
            if let historyStore { for id in request.flowIDs { if (try? await historyStore.hide(flowID: id, userID: viewer)) != nil { inHistory += 1 } } }
            return try ConfigurationWire.encoder.encode(HideResult(hiddenInTraffic: inTraffic, hiddenInHistory: inHistory))
        }
    }
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(PromptCancelRequest.self, payload)
            let tokens = try await coordinator.cancelPrompt(
                token: request.token, principal: principal, includeOtherTerminatedOfSameExecutable: request.includeOtherTerminatedOfSameExecutable)
            return try ConfigurationWire.encoder.encode(PromptCancelResult(cancelled: tokens))
        }
    }
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in
            try ConfigurationWire.encoder.encode(PromptCancelResult(cancelled: try await coordinator.cancelTerminatedPrompts(principal: principal)))
        }
    }
    private func requireSubscriptions() throws -> any SubscriptionManaging {
        guard let subscriptionManager else { throw ServiceReplyError.unavailable }
        return subscriptionManager
    }
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(try await requireSubscriptions().list()) }
    }
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let descriptor = try decode(SubscriptionDescriptor.self, payload)
            let manager = try requireSubscriptions()
            try await requireConfiguration().authorizeSubscriptionWrite(as: actor)
            return try ConfigurationWire.encoder.encode(try await manager.add(descriptor))
        }
    }
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(SubscriptionRemoval.self, payload)
            let manager = try requireSubscriptions()
            let service = try requireConfiguration()
            try await service.authorizeSubscriptionWrite(as: actor)
            try await manager.remove(id: request.id, deleteRules: request.deleteRules)
            return try ConfigurationWire.encoder.encode(await service.revisions())
        }
    }
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(SubscriptionActivation.self, payload)
            let manager = try requireSubscriptions()
            try await requireConfiguration().authorizeSubscriptionWrite(as: actor)
            return try ConfigurationWire.encoder.encode(try await manager.setActive(id: request.id, active: request.active))
        }
    }
    func setSubscriptionSchedule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(SubscriptionScheduleChange.self, payload)
            let manager = try requireSubscriptions()
            try await requireConfiguration().authorizeSubscriptionWrite(as: actor)
            return try ConfigurationWire.encoder.encode(try await manager.setInterval(id: request.id, seconds: request.updateIntervalSeconds))
        }
    }
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(SubscriptionUpdateRequest.self, payload)
            let manager = try requireSubscriptions()
            try await requireConfiguration().authorizeSubscriptionWrite(as: actor)
            return try ConfigurationWire.encoder.encode(try await manager.update(id: request.id, force: request.force))
        }
    }
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireConfiguration().activeProfileState()) }
    }
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let change = try decode(ActiveProfileChange.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().setActiveProfile(change.profileID, as: actor))
        }
    }
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireConfiguration().networkStatus()) }
    }
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(try requireConfiguration().filterVerifier.status()) }
    }
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in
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
            return try ConfigurationWire.encoder.encode(await changes.snapshot(for: principal))
        }
    }
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(await requireTraffic().status()) }
    }
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in
            guard coordinator.identityGuard != nil else { throw ServiceReplyError.unavailable }
            return try ConfigurationWire.encoder.encode(await requireConfiguration().codeRequirements())
        }
    }
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(IdentityChangeReply.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().resolveIdentityChange(request, principal: principal, as: actor))
        }
    }
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(CodeRequirementRemoval.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().removeCodeRequirement(key: request.key, as: actor))
        }
    }
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let request = try decode(RecryptRequest.self, payload)
            return try ConfigurationWire.encoder.encode(try await requireConfiguration().recrypt(request, as: actor))
        }
    }
    /// Log verbosity is administrator-only, and subject to the terminal / scripting settings like every other write.
    private func requireLogAdministrator() async throws {
        guard actor.isAdministrator else { throw ServiceReplyError.unauthorized }
        if let configurationService { try await configurationService.authorizeSubscriptionWriteOrigin(as: actor) }
    }
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in
            try await requireLogAdministrator()
            return try ConfigurationWire.encoder.encode(ServiceLog.shared.categories())
        }
    }
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            try await requireLogAdministrator()
            let change = try decode(LogCategoryChange.self, payload)
            let state = try ServiceLog.shared.apply(change)
            Log.notice(.ipc, "Log category changed", detail: "\(change.name)=\(change.level.rawValue)")
            return try ConfigurationWire.encoder.encode(state)
        }
    }
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound() else {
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
    /// Other users' DNS entries: an administrator only, and only while "Hide my connections from other users" is off. Same rule as the traffic list.
    private func mayShowOthers(_ requested: Bool?) async -> Bool {
        guard requested == true, actor.isAdministrator, let configurationService else { return false }
        return !(await configurationService.enforcedSettings().hideConnectionsFromOtherUsers)
    }
    func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply) { [self] in try ConfigurationWire.encoder.encode(try requireDNS().metricsSnapshot()) }
    }
    func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let hub = try requireDNS()
            let filter = try decode(DNSLogFilter.self, payload)
            let others = await mayShowOthers(filter.includeOtherUsers)
            return try ConfigurationWire.encoder.encode(try hub.query(filter, limit: limit, viewer: principal.userID, includeOthers: others))
        }
    }
    func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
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
            return try ConfigurationWire.encoder.encode(
                DNSSubscriptionReply(metrics: hub.metricsSnapshot(), lastLogSequence: hub.lastLogSequence, capacity: hub.capacity))
        }
    }
    func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound() else {
            reply(false)
            return
        }
        unsubscribeDNS()
        reply(true)
    }
    func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        run(reply, payload: payload) { [self] in
            let query = try decode(TrafficGeoSummaryQuery.self, payload)
            let others = await mayShowOthers(query.includeOtherUsers)
            return try ConfigurationWire.encoder.encode(try await requireTraffic().geoSummary(viewer: principal.userID, includeOtherUsers: others, query))
        }
    }
    private func messageIsBound() -> Bool {
        guard let current = NSXPCConnection.current() else { return false }
        return current.effectiveUserIdentifier == principal.userID && "audit-session:\(current.auditSessionIdentifier)" == principal.sessionID
    }
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound(), let historyStore, operations.begin() else {
            reply(nil, "History unavailable")
            return
        }
        Task {
            defer { operations.end() }
            do { reply(try JSONEncoder().encode(await historyStore.snapshot(viewerUID: principal.userID)), nil) } catch { reply(nil, "History read failed") }
        }
    }
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound(), historyStore != nil || traffic != nil, let id = UUID(uuidString: flowID), id.uuidString == flowID, operations.begin() else {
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
        guard messageIsBound(), operations.begin() else {
            reply(nil, "Unauthorized peer context")
            return
        }
        Task {
            defer { operations.end() }
            let prompts = await coordinator.outstandingPrompts(for: principal)
            do { reply(try JSONEncoder().encode(prompts), nil) } catch { reply(nil, "Response encoding failed") }
        }
    }
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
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
                reply(try JSONEncoder().encode(result), nil)
            } catch { reply(nil, "Response rejected") }
        }
    }
}

/// Configures an XPC listener with mandatory per-message code identity checks before activation.
/// Passing an anonymous listener permits local transport tests without launchd or system changes.
public final class AuthenticatedAgentListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public let listener: NSXPCListener
    private let pin: PeerCodePin
    private let coordinator: PolicyCoordinator
    private let history: ConnectionHistoryStore?
    private let configuration: ConfigurationService?
    private let traffic: TrafficStatsHub?
    private let writers: Set<UInt32>?
    private let subscriptions: (any SubscriptionManaging)?
    private let changes: ServiceChangeHub?
    private let dns: DNSTelemetryHub?
    private let classifier: any ClientOriginClassifying
    private let lock = NSLock()
    private var stopping = false
    private var connections: [ObjectIdentifier: (NSXPCConnection, ListenerOperationGate)] = [:]
    /// - Parameter configurationWriters: user IDs allowed to change the configuration and settings or to store a
    ///   rule with a reply. nil allows every user whose connection passed the code pin; reads are always allowed
    ///   for the pinned agent. Pass the console owner / admin users when several people share the machine.
    /// - Parameter subscriptions: the host's subscription manager; without one the subscription calls answer `unavailable`.
    /// - Parameter changes: the hub that feeds `AgentChangeReceiver`; without one `subscribeToChanges` answers `unavailable`.
    /// - Parameter originClassifier: decides once per connection whether the client runs under a terminal or a scripting host.
    public init(
        listener: NSXPCListener, pin: PeerCodePin, coordinator: PolicyCoordinator, history: ConnectionHistoryStore? = nil,
        configuration: ConfigurationService? = nil, traffic: TrafficStatsHub? = nil, configurationWriters: Set<UInt32>? = nil,
        subscriptions: (any SubscriptionManaging)? = nil, changes: ServiceChangeHub? = nil,
        originClassifier: any ClientOriginClassifying = ProcessAncestryClassifier(),
        dnsTelemetry: DNSTelemetryHub? = nil
    ) {
        self.dns = dnsTelemetry
        self.listener = listener
        self.pin = pin
        self.coordinator = coordinator
        self.history = history
        self.configuration = configuration
        self.traffic = traffic
        self.writers = configurationWriters
        self.subscriptions = subscriptions
        self.changes = changes
        self.classifier = originClassifier
        super.init()
        listener.delegate = self
    }
    public func activate() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { return }
        listener.activate()
    }
    /// Initiates shutdown. Use awaited stop() before a final persistent history checkpoint.
    public func invalidate() {
        let entries = beginShutdown()
        for entry in entries {
            let gate = entry.1
            Task { await gate.closeAndWait() }
        }
    }
    public func stop() async {
        let entries = beginShutdown()
        for entry in entries { await entry.1.closeAndWait() }
    }
    private func beginShutdown() -> [(NSXPCConnection, ListenerOperationGate)] {
        lock.lock()
        stopping = true
        let entries = Array(connections.values)
        lock.unlock()
        listener.invalidate()
        for entry in entries { entry.0.invalidate() }
        return entries
    }
    private func remove(_ id: ObjectIdentifier) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let principal = AgentPrincipal(userID: connection.effectiveUserIdentifier, sessionID: "audit-session:\(connection.auditSessionIdentifier)")
        let endpoint = AgentEndpoint(
            coordinator: coordinator, principal: principal, history: history, configuration: configuration, traffic: traffic, writers: writers,
            subscriptions: subscriptions, changes: changes, dns: dns, origin: classifier.origin(ofProcess: connection.processIdentifier), connection: connection
        )
        let id = ObjectIdentifier(connection)
        lock.lock()
        guard !stopping else {
            lock.unlock()
            return false
        }
        connections[id] = (connection, endpoint.operations)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.exportedInterface = NSXPCInterface(with: AgentRPC.self)
        connection.exportedObject = endpoint
        connection.remoteObjectInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        connection.invalidationHandler = { [weak self] in
            endpoint.unsubscribeAll()
            Task {
                await endpoint.operations.closeAndWait()
                self?.remove(id)
            }
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        lock.unlock()
        return true
    }
}
