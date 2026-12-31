import Foundation
import Darwin
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary

public enum AgentClientError: Error, Equatable, Sendable {
    case invalidConfiguration, disconnected, interrupted, timedOut, malformedReply
    case oversizedReply, oversizedRequest, invalidAction, remote(String), unauthorizedReply
    /// A stable error code returned by the service's configuration, reply and monitor calls.
    case service(ServiceReplyError)
}

public struct AgentServiceConfiguration: Sendable {
    public let serviceName: String
    public let peerPin: PeerCodePin
    public let privileged: Bool
    public let timeoutSeconds: TimeInterval
    public init(serviceName: String, peerPin: PeerCodePin, privileged: Bool = true, timeoutSeconds: TimeInterval = 5) throws {
        guard !serviceName.isEmpty, serviceName.utf8.count <= 255,
            serviceName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }),
            timeoutSeconds.isFinite, timeoutSeconds > 0, timeoutSeconds <= 60
        else { throw AgentClientError.invalidConfiguration }
        self.serviceName = serviceName
        self.peerPin = peerPin
        self.privileged = privileged
        self.timeoutSeconds = timeoutSeconds
    }
}

/// Synchronizes all completion causes, including cancellation before the continuation is installed.
/// The result is retained until installation; a continuation is resumed at most once.
final class ReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, any Error>?
    private var result: Result<Data, any Error>?
    private var timer: DispatchWorkItem?
    private let finished: @Sendable () -> Void
    init(finished: @escaping @Sendable () -> Void) { self.finished = finished }
    @discardableResult func install(_ continuation: CheckedContinuation<Data, any Error>) -> Bool {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }
    func setTimer(_ timer: DispatchWorkItem) {
        lock.lock()
        if result != nil {
            lock.unlock()
            timer.cancel()
            return
        }
        self.timer = timer
        lock.unlock()
    }
    func finish(_ value: Result<Data, any Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let current = continuation
        continuation = nil
        let pendingTimer = timer
        timer = nil
        lock.unlock()
        pendingTimer?.cancel()
        finished()
        current?.resume(with: value)
    }
    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return result != nil
    }
}

/// Original pinned XPC client. It exposes no wildcard peer requirement and performs no installation.
/// Peer identities come from authenticated installation configuration, never a remote response.
public final class AgentClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var pending: [UUID: @Sendable (any Error) -> Void] = [:]
    private let timeout: TimeInterval
    /// The service answers an update only once the list is downloaded, and gives a slow server 120 seconds.
    static let downloadPatience: TimeInterval = 130
    private let maximumReplyBytes = 8 * 1024 * 1024
    public let principal: AgentPrincipal
    private let changeReceiver = ChangeReceiver()
    /// Called, off the main actor, for every pushed change notification once `subscribeToChanges()` succeeded.
    public var onChange: (@Sendable (ChangeNotification) -> Void)? { didSet { changeReceiver.setHandler(onChange) } }
    /// Called, off the main actor, for every pushed DNS update once `subscribeToDNS()` succeeded.
    public var onDNSUpdate: (@Sendable (DNSPush) -> Void)? { didSet { changeReceiver.setDNSHandler(onDNSUpdate) } }

    /// Called once, off the main actor, when the connection ends, so nobody has to ask to find out.
    public var onLost: (@Sendable () -> Void)? {
        get { lock.withLock { lost } }
        set { lock.withLock { lost = newValue } }
    }
    private var lost: (@Sendable () -> Void)?

    public convenience init(configuration: AgentServiceConfiguration) throws {
        let connection = NSXPCConnection(machServiceName: configuration.serviceName, options: configuration.privileged ? .privileged : [])
        try self.init(connection: connection, peerPin: configuration.peerPin, timeoutSeconds: configuration.timeoutSeconds)
    }
    /// Exact pinned anonymous endpoint, intended for local transport verification and explicit hosts.
    public convenience init(listenerEndpoint: NSXPCListenerEndpoint, peerPin: PeerCodePin, timeoutSeconds: TimeInterval = 5) throws {
        try self.init(connection: NSXPCConnection(listenerEndpoint: listenerEndpoint), peerPin: peerPin, timeoutSeconds: timeoutSeconds)
    }
    private init(connection: NSXPCConnection, peerPin: PeerCodePin, timeoutSeconds: TimeInterval) throws {
        guard timeoutSeconds.isFinite, timeoutSeconds > 0, timeoutSeconds <= 60 else { throw AgentClientError.invalidConfiguration }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let subject = try AuditProcessIdentity.inspectToken(token)
        principal = AgentPrincipal(userID: subject.effectiveUserID, sessionID: "audit-session:\(subject.auditSessionID)")
        timeout = timeoutSeconds
        self.connection = connection
        connection.setCodeSigningRequirement(peerPin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.exportedInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        connection.exportedObject = changeReceiver
        connection.interruptionHandler = { [weak self] in self?.failConnection(AgentClientError.interrupted) }
        connection.invalidationHandler = { [weak self] in self?.failConnection(AgentClientError.disconnected) }
        connection.resume()
    }
    deinit { disconnect() }
    public func disconnect() { failConnection(AgentClientError.disconnected) }

    public func fetchPrompts() async throws -> [Prompt] {
        let data = try await request { proxy, reply in proxy.prompts(withReply: reply) }
        let prompts = try WireCoding.decoder.decode([Prompt].self, from: data)
        guard prompts.count <= 256, Set(prompts.map(\.token)).count == prompts.count,
            prompts.allSatisfy(mayAnswer)
        else { throw AgentClientError.unauthorizedReply }
        return prompts
    }
    /// A prompt of this user, or of a macOS service account, which the service sends to an administrator only. The principal is its flow's.
    func mayAnswer(_ prompt: Prompt) -> Bool {
        prompt.principal.userID == prompt.flow.userID && prompt.principal.sessionID == prompt.flow.loginSessionID
            && (prompt.flow.userID == principal.userID || SystemAccounts.contains(prompt.flow.userID))
    }
    /// Answers a prompt. The token says which question was answered; the decision may be about another connection than the one the prompt
    /// showed, because equal attempts share a prompt and the one shown may have closed since.
    public func respond(token: UUID, action: Action) async throws -> ServiceDecision {
        guard action == .allow || action == .deny else { throw AgentClientError.invalidAction }
        let data = try await request { proxy, reply in proxy.respond(token: token.uuidString, action: action.rawValue, withReply: reply) }
        let result = try WireCoding.decoder.decode(ServiceDecision.self, from: data)
        guard result.action == action else { throw AgentClientError.malformedReply }
        return result
    }

    public func fetchHistory() async throws -> UserHistorySnapshot {
        let data = try await request { proxy, reply in proxy.history(withReply: reply) }
        let snapshot = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: data)
        // An administrator gets the connections of system accounts with their own, never another person's.
        guard snapshot.userID == principal.userID,
            snapshot.connections.allSatisfy({ $0.descriptor.userID == principal.userID || SystemAccounts.contains($0.descriptor.userID) })
        else {
            throw AgentClientError.unauthorizedReply
        }
        return snapshot
    }
    public func hideHistory(flowID: String) async throws {
        guard let id = UUID(uuidString: flowID), id.uuidString == flowID else { throw AgentClientError.invalidConfiguration }
        let data = try await request { proxy, reply in
            proxy.hide(flowID: flowID) { success in reply(Data([success ? 1 : 0]), nil) }
        }
        guard data == Data([1]) else { throw AgentClientError.remote("History hide rejected") }
    }

    // MARK: Configuration, rule replies and monitor statistics (service AgentRPC, added 27 October 2026)

    /// Answers a prompt, optionally with the rule the user chose. The service validates and stores the rule and fills
    /// lifetime tokens; `once` lifetimes must be sent as no rule. A rejected rule leaves the prompt pending. As in `respond`, the decision
    /// may be about another connection than the one the prompt showed.
    public func respondWithRule(token: UUID, action: Action, rule: Rule?, rememberIdentity: Bool? = nil) async throws -> PromptReplyResult {
        guard action == .allow || action == .deny else { throw AgentClientError.invalidAction }
        let payload = try WireCoding.encoder.encode(PromptReply(token: token, action: action, rule: rule, rememberIdentity: rememberIdentity))
        let result: PromptReplyResult = try await call { proxy, reply in proxy.respondWithRule(payload: payload, withReply: reply) }
        guard result.decision.action == action else { throw AgentClientError.malformedReply }
        return result
    }
    public func configurationRevisions() async throws -> ConfigurationRevisions {
        try await call { proxy, reply in proxy.configurationRevisions(withReply: reply) }
    }
    /// `configuration(with:)` is the one for a client that needs the entries of the lists: this answer has them all in one piece.
    public func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot {
        try await call { proxy, reply in proxy.configuration(includeBlocklistRules: includeBlocklistRules, withReply: reply) }
    }
    public func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult {
        guard !change.operations.isEmpty, change.operations.count <= ConfigurationWire.maximumOperations else { throw AgentClientError.invalidConfiguration }
        let payload = try change.payload()
        guard payload.count <= ConfigurationWire.maximumRequestBytes else { throw AgentClientError.oversizedRequest }
        return try await call { proxy, reply in proxy.updateConfiguration(payload: payload, withReply: reply) }
    }
    public func settings() async throws -> SettingsSnapshot {
        try await call { proxy, reply in proxy.settings(withReply: reply) }
    }
    public func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions {
        guard change.data.count <= ConfigurationWire.maximumSettingsBytes else { throw AgentClientError.invalidConfiguration }
        let payload = try WireCoding.encoder.encode(change)
        return try await call { proxy, reply in proxy.updateSettings(payload: payload, withReply: reply) }
    }
    public func trafficTop(_ query: TrafficTopQuery) async throws -> [TrafficRank] {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in proxy.trafficTop(payload: payload, withReply: reply) }
    }
    public func trafficSeries(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in proxy.trafficSeries(payload: payload, withReply: reply) }
    }
    public func trafficConnections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in proxy.trafficConnections(payload: payload, withReply: reply) }
    }
    public func trafficOverview() async throws -> TrafficOverview {
        try await call { proxy, reply in proxy.trafficOverview(withReply: reply) }
    }
    public func ruleUsage() async throws -> [RuleUsageEntry] {
        try await call { proxy, reply in proxy.ruleUsage(withReply: reply) }
    }
    public func hideConnections(flowIDs: [String]) async throws -> HideResult {
        guard !flowIDs.isEmpty, flowIDs.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else { throw AgentClientError.invalidConfiguration }
        let payload = try WireCoding.encoder.encode(HideRequest(flowIDs: flowIDs))
        return try await call { proxy, reply in proxy.hideConnections(payload: payload, withReply: reply) }
    }

    // MARK: Cancel, subscriptions, profile, status, push (service AgentRPC, 28 October 2026)

    /// Cancels a prompt whose process has ended. With `includeOthers`, the user's other ended prompts of the same executable go too.
    public func cancelPrompt(token: UUID, includeOthers: Bool) async throws -> PromptCancelResult {
        let payload = try WireCoding.encoder.encode(PromptCancelRequest(token: token, includeOtherTerminatedOfSameExecutable: includeOthers))
        return try await call { proxy, reply in proxy.cancelPrompt(payload: payload, withReply: reply) }
    }
    public func cancelTerminatedPrompts() async throws -> PromptCancelResult {
        try await call { proxy, reply in proxy.cancelTerminatedPrompts(withReply: reply) }
    }
    public func subscriptions() async throws -> [SubscriptionInfo] { try await call { proxy, reply in proxy.subscriptions(withReply: reply) } }
    public func addSubscription(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo {
        let payload = try WireCoding.encoder.encode(descriptor)
        return try await call { proxy, reply in proxy.addSubscription(payload: payload, withReply: reply) }
    }
    public func removeSubscription(id: String, deleteRules: Bool) async throws -> ConfigurationRevisions {
        let payload = try WireCoding.encoder.encode(SubscriptionRemoval(id: id, deleteRules: deleteRules))
        return try await call { proxy, reply in proxy.removeSubscription(payload: payload, withReply: reply) }
    }
    public func setSubscriptionActive(id: String, active: Bool) async throws -> SubscriptionInfo {
        let payload = try WireCoding.encoder.encode(SubscriptionActivation(id: id, active: active))
        return try await call { proxy, reply in proxy.setSubscriptionActive(payload: payload, withReply: reply) }
    }
    public func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo {
        let payload = try WireCoding.encoder.encode(SubscriptionScheduleChange(id: id, updateIntervalSeconds: seconds))
        return try await call { proxy, reply in Self.optional(proxy.setSubscriptionSchedule?(payload: payload, withReply: reply), else: reply) }
    }
    public func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult {
        let payload = try WireCoding.encoder.encode(SubscriptionUpdateRequest(id: id, force: force))
        return try await call(within: Self.downloadPatience) { proxy, reply in proxy.updateSubscription(payload: payload, withReply: reply) }
    }
    public func activeProfile() async throws -> ActiveProfileState { try await call { proxy, reply in proxy.activeProfile(withReply: reply) } }
    public func setActiveProfile(_ id: String?) async throws -> ActiveProfileState {
        let payload = try WireCoding.encoder.encode(ActiveProfileChange(profileID: id))
        return try await call { proxy, reply in proxy.setActiveProfile(payload: payload, withReply: reply) }
    }
    /// Takes the choice by hand back: the Focus and the network decide again.
    public func releaseProfileChoice() async throws -> ActiveProfileState {
        let payload = try WireCoding.encoder.encode(ActiveProfileChange.release)
        return try await call { proxy, reply in proxy.setActiveProfile(payload: payload, withReply: reply) }
    }
    public func networkStatus() async throws -> NetworkStatus { try await call { proxy, reply in proxy.networkStatus(withReply: reply) } }
    public func filterVerification() async throws -> FilterVerificationStatus { try await call { proxy, reply in proxy.filterVerification(withReply: reply) } }
    public func trafficStatus() async throws -> TrafficStoreStatus { try await call { proxy, reply in proxy.trafficStatus(withReply: reply) } }
    /// Registers for pushed change hints. The reply is the current state (sequence 0). Polling stays the fallback.
    public func subscribeToChanges() async throws -> ChangeNotification {
        try await call { proxy, reply in proxy.subscribeToChanges(withReply: reply) }
    }
    @discardableResult public func unsubscribeFromChanges() async throws -> Bool {
        let data = try await request { proxy, reply in proxy.unsubscribeFromChanges { ok in reply(Data([ok ? 1 : 0]), nil) } }
        return data == Data([1])
    }

    // MARK: DNS dashboard and log, world map (service AgentRPC, optional calls)

    /// Latest metrics of the DNS proxy (`stale` after 30 s without a report).
    public func dnsMetrics() async throws -> DNSMetricsSnapshot {
        try await call { proxy, reply in Self.optional(proxy.dnsMetrics?(withReply: reply), else: reply) }
    }
    /// `limit` is 1...1000. Without `afterSequence` the newest matches; with it the oldest after the cursor.
    public func dnsLog(filter: DNSLogFilter = DNSLogFilter(), limit: Int = 200) async throws -> DNSLogResult {
        guard (1...1000).contains(limit) else { throw AgentClientError.invalidConfiguration }
        let payload = try WireCoding.encoder.encode(filter)
        return try await call { proxy, reply in Self.optional(proxy.dnsLog?(payload: payload, limit: limit, withReply: reply), else: reply) }
    }
    /// Registers for `onDNSUpdate`. Log production on the proxy stays on while a subscription exists.
    public func subscribeToDNS(_ subscription: DNSSubscription = DNSSubscription()) async throws -> DNSSubscriptionReply {
        let payload = try WireCoding.encoder.encode(subscription)
        return try await call { proxy, reply in Self.optional(proxy.subscribeToDNS?(payload: payload, withReply: reply), else: reply) }
    }
    @discardableResult public func unsubscribeFromDNS() async throws -> Bool {
        let data = try await request { proxy, reply in
            Self.optional(proxy.unsubscribeFromDNS?(withReply: { ok in reply(Data([ok ? 1 : 0]), nil) }), else: reply)
        }
        return data == Data([1])
    }
    /// Connections and bytes per location (or country) over a time window. The reply carries the licence attribution to show.
    public func trafficGeoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in Self.optional(proxy.trafficGeoSummary?(payload: payload, withReply: reply), else: reply) }
    }
    /// Which program talked to which server, kept for good. `windowSeconds` nil is all time.
    public func trafficDestinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in Self.optional(proxy.trafficDestinations?(payload: payload, withReply: reply), else: reply) }
    }
    /// What the caller's programs did for the first time: new servers, new programs, new builds.
    public func trafficNewActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        let payload = try WireCoding.encoder.encode(query)
        return try await call { proxy, reply in Self.optional(proxy.trafficNewActivity?(payload: payload, withReply: reply), else: reply) }
    }
    /// Deletes the recorded history of every user and commits that to disk before it returns. A writer's call; the rule usage stays
    /// unless `includeRuleUsage`.
    public func acceptStatisticsRollback() async throws -> TrafficStoreStatus {
        try await call { proxy, reply in Self.optional(proxy.acceptStatisticsRollback?(withReply: reply), else: reply) }
    }
    public func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus {
        try await call { proxy, reply in Self.optional(proxy.subscriptionStoreStatus?(withReply: reply), else: reply) }
    }
    /// The service takes its data with it when macOS stops it within the time the answer names. `false` takes the word back.
    public func setErasesOnRemoval(_ erases: Bool) async throws -> RemovalNotice {
        try await call { proxy, reply in Self.optional(proxy.setErasesOnRemoval?(erases, withReply: reply), else: reply) }
    }
    public func eraseHistory(includeRuleUsage: Bool = false) async throws -> EraseHistoryResult {
        let payload = try WireCoding.encoder.encode(EraseHistoryRequest(includeRuleUsage: includeRuleUsage ? true : nil))
        return try await call { proxy, reply in Self.optional(proxy.eraseHistory?(payload: payload, withReply: reply), else: reply) }
    }
    /// A service that lacks an optional call answers "unavailable", like any service error.
    static func optional(_ sent: Void?, else reply: @Sendable (Data?, String?) -> Void) {
        if sent == nil { reply(nil, "unavailable") }
    }

    // MARK: Application change protection, re-encryption, logging (service AgentRPC, 28 October 2026)

    public func codeRequirements() async throws -> [CodeRequirementRecord] { try await call { proxy, reply in proxy.codeRequirements(withReply: reply) } }
    /// Answers the code-signature issue panel of a prompt whose `identityChange` is set. Cancel needs no call.
    public func resolveIdentityChange(token: UUID, action: IdentityChangeAction) async throws -> IdentityChangeResult {
        let payload = try WireCoding.encoder.encode(IdentityChangeReply(token: token, action: action))
        return try await call { proxy, reply in proxy.resolveIdentityChange(payload: payload, withReply: reply) }
    }
    public func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord] {
        guard !key.isEmpty else { throw AgentClientError.invalidConfiguration }
        let payload = try WireCoding.encoder.encode(CodeRequirementRemoval(key: key))
        return try await call { proxy, reply in proxy.removeCodeRequirement(payload: payload, withReply: reply) }
    }
    /// Administrator only. Rewrites the encrypted stores under a new key identifier.
    public func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult {
        guard !newKeyIdentifier.isEmpty, newKeyIdentifier.utf8.count <= 128 else { throw AgentClientError.invalidConfiguration }
        let payload = try WireCoding.encoder.encode(RecryptRequest(expectedRevision: expectedRevision, newKeyIdentifier: newKeyIdentifier))
        return try await call { proxy, reply in proxy.recryptConfiguration(payload: payload, withReply: reply) }
    }
    public func logCategories() async throws -> [LogCategoryInfo] { try await call { proxy, reply in proxy.logCategories(withReply: reply) } }
    /// Administrator only. `name` is a category or "*" for every category.
    public func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] {
        let payload = try WireCoding.encoder.encode(LogCategoryChange(name: name, level: level))
        return try await call { proxy, reply in proxy.setLogCategory(payload: payload, withReply: reply) }
    }

    /// Sends one request, maps service error codes, and decodes the JSON reply with the service's coders.
    /// `patience` is for a call that waits for more than the service itself.
    func call<T: Decodable>(
        within patience: TimeInterval? = nil, _ send: @escaping @Sendable (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> T {
        let data: Data
        do { data = try await request(within: patience, send) } catch AgentClientError.remote(let message) {
            throw AgentClientError.service(ServiceReplyError(wire: message))
        }
        do { return try WireCoding.decoder.decode(T.self, from: data) } catch { throw AgentClientError.malformedReply }
    }

    private func request(
        within patience: TimeInterval? = nil, _ send: @escaping @Sendable (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> Data {
        let id = UUID()
        let gate = ReplyGate { [weak self] in self?.remove(id) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard let connection = register(id, failure: { gate.finish(.failure($0)) }) else {
                    gate.finish(.failure(AgentClientError.disconnected))
                    gate.install(continuation)
                    return
                }
                guard gate.install(continuation) else {
                    remove(id)
                    return
                }
                let deadline = DispatchWorkItem { gate.finish(.failure(AgentClientError.timedOut)) }
                gate.setTimer(deadline)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + (patience ?? timeout), execute: deadline)
                guard !gate.isFinished else { return }
                guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? AgentRPC else {
                    gate.finish(.failure(AgentClientError.malformedReply))
                    return
                }
                send(proxy) { [maximumReplyBytes] data, error in
                    if let error {
                        gate.finish(.failure(AgentClientError.remote(String(error.prefix(4096)))))
                    } else if let data {
                        guard data.count <= maximumReplyBytes else {
                            gate.finish(.failure(AgentClientError.oversizedReply))
                            return
                        }
                        gate.finish(.success(data))
                    } else {
                        gate.finish(.failure(AgentClientError.malformedReply))
                    }
                }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }
    private func register(_ id: UUID, failure: @escaping @Sendable (any Error) -> Void) -> NSXPCConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard let connection else { return nil }
        pending[id] = failure
        return connection
    }
    private func remove(_ id: UUID) {
        lock.lock()
        pending.removeValue(forKey: id)
        lock.unlock()
    }
    private func failConnection(_ error: any Error) {
        lock.lock()
        let old = connection
        connection = nil
        let failures = Array(pending.values)
        pending.removeAll()
        let tell = lost
        lost = nil
        lock.unlock()
        old?.invalidate()
        for failure in failures { failure(error) }
        tell?()
    }
}
