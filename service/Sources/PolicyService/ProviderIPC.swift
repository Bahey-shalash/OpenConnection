import Foundation
import PolicyCore
import ConnectionHistory

/// Wire format accepted exclusively by the separately code-pinned filter-provider endpoint.
/// Receiving these bytes through the agent interface never grants provider authority.
public struct ProviderFlowEnvelope: Codable, Sendable {
    public var id: UUID
    public var sourceAppAuditToken: Data
    public var sourceProcessAuditToken: Data?
    public var direction: Direction
    public var transport: Transport
    public var remoteAddress: String
    public var remotePort: UInt16?
    public var assertedHostname: String?
    public var observedAt: Date
    public init(
        id: UUID, sourceAppAuditToken: Data, sourceProcessAuditToken: Data? = nil, direction: Direction, transport: Transport, remoteAddress: String,
        remotePort: UInt16? = nil, assertedHostname: String? = nil, observedAt: Date = Date()
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.assertedHostname = assertedHostname
        self.observedAt = observedAt
    }
}
public struct ProviderEvaluation: Codable, Sendable {
    public enum State: String, Codable, Sendable { case pending, decided }
    public let state: State
    public let decision: ServiceDecision?
}

public struct ProviderReport: Codable, Sendable {
    public let flowID: UUID
    public let disposition: Action
    public let observation: TrafficObservation
    public init(flowID: UUID, disposition: Action, observation: TrafficObservation) {
        self.flowID = flowID
        self.disposition = disposition
        self.observation = observation
    }
}

@objc public protocol ProviderRPC {
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void)
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
    func evaluate(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func poll(flowID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    func retire(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    /// DNS-proxy provider role: one completed exchange, as `DNSObservationEnvelope` JSON.
    func observeDNS(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
    /// DNS-proxy provider role (added 27 October 2026): -> `ActiveDNSProfileReply` JSON, so the proxy follows a profile switch
    /// without a restart. The error string is set (and the data nil) when the service cannot answer; the caller then keeps the
    /// profile it has instead of treating the failure as "no active profile".
    func activeDNSProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 27 October 2026): `DNSMetricsReport` JSON -> `DNSTelemetryAck`. Kept in memory only.
    func sendDNSMetrics(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role: `DNSLogBatch` JSON -> `DNSTelemetryAck`. The ack says whether anyone is watching the log, so the proxy
    /// can stop producing entries when nobody is.
    func sendDNSLogEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 28 October 2026): -> the proxy's settings dictionary as JSON, as the app stored it with the
    /// service settings (`settings.dnsProxy`). macOS does not hand the saved `providerConfiguration` to a DNS proxy system
    /// extension, and the vendor's extension likewise takes its DNS encryption configuration from its own settings. The error
    /// string is set when none is stored.
    func dnsProxySettings(withReply reply: @escaping @Sendable (Data?, String?) -> Void)
    /// DNS-proxy provider role (added 28 October 2026, clone only): `DNSBlockRequest` JSON -> `DNSBlockReply` JSON, one answer per query.
    /// The proxy answers a blocked name itself instead of resolving it. The proxy fails open (resolves normally) when this errors or is slow.
    func dnsBlockDecisions(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void)
}

/// The only profile fact a provider learns: which profile is active. Rules, mode and profile contents stay behind the agent role.
public struct ActiveDNSProfileReply: Codable, Equatable, Sendable {
    /// nil when no profile is active.
    public var profileID: String?
    public var changedAt: Date?
    public init(profileID: String?, changedAt: Date? = nil) {
        self.profileID = profileID
        self.changedAt = changedAt
    }
}

actor ProviderSession {
    let coordinator: PolicyCoordinator
    let history: ConnectionHistoryStore?
    let dns: DNSAttributionService?
    let traffic: TrafficStatsHub?
    let bootID: String?
    let verifier: FilterVerifier?
    let dnsTelemetry: DNSTelemetryHub?
    let processResolver: any DNSProcessResolving
    let proxySettings: (@Sendable () async -> Data?)?
    let dnsBlockingEnabled: (@Sendable () async -> Bool)?
    let queryIdentity: any DNSQueryIdentityResolving
    let owner = UUID()
    /// Last accepted cumulative counters per flow, to turn reports into byte deltas for the traffic statistics.
    var cumulative: [String: TrafficCounter] = [:]
    var resolvedFlows: [String: ResolvedFlow] = [:]
    /// Per admitted flow: the time the filter observed it (a measurement for reports and history) and the service's own time of the
    /// first admission, which is the flow's `timestamp` for rule lifetimes (BUG-SVC-03). Set before the first suspension point, so a
    /// repeated or concurrent admission of the same flow presents the same timestamp.
    var admissionTimes: [String: (observed: Date, trusted: Date)] = [:]
    var reported: [String: ConnectionDescriptor] = [:]
    var admitted = Set<String>()
    var closed = false
    private var fullyClosed = false
    private var activeOperations = 0
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []
    private var closeWaiters: [CheckedContinuation<Void, Never>] = []
    private func beginOperation() throws {
        guard !closed else { throw ServiceError.stopped }
        activeOperations += 1
    }
    private func endOperation() {
        activeOperations -= 1
        if activeOperations == 0 {
            let ready = operationWaiters
            operationWaiters.removeAll()
            for continuation in ready { continuation.resume() }
        }
    }
    init(
        coordinator: PolicyCoordinator, history: ConnectionHistoryStore?, dns: DNSAttributionService? = nil, traffic: TrafficStatsHub? = nil,
        bootID: String? = nil, verifier: FilterVerifier? = nil,
        dnsTelemetry: DNSTelemetryHub? = nil, processResolver: any DNSProcessResolving = AuditDNSProcessResolver(),
        proxySettings: (@Sendable () async -> Data?)? = nil,
        dnsBlockingEnabled: (@Sendable () async -> Bool)? = nil, queryIdentity: any DNSQueryIdentityResolving = TrustedDNSQueryIdentityResolver()
    ) {
        self.coordinator = coordinator
        self.history = history
        self.dns = dns
        self.traffic = traffic
        self.bootID = bootID
        self.verifier = verifier
        self.dnsTelemetry = dnsTelemetry
        self.processResolver = processResolver
        self.proxySettings = proxySettings
        self.dnsBlockingEnabled = dnsBlockingEnabled
        self.queryIdentity = queryIdentity
    }
    /// One decision per query. The asking process is resolved here from its audit token with the filter's own resolver; a token that
    /// cannot be resolved is treated as an unknown process, so only rules that name no process apply. Blocked answers count once in the
    /// rule usage. Names that are not plain hostnames are never blocked.
    func dnsBlockDecisions(_ request: DNSBlockRequest) async throws -> DNSBlockReply {
        try beginOperation()
        defer { endOperation() }
        guard !closed else { throw ServiceError.stopped }
        guard (1...DNSBlockRequest.maximumQueries).contains(request.queries.count) else { throw ServiceReplyError.invalid("Query count") }
        guard await dnsBlockingEnabled?() ?? true else { return DNSBlockReply(answers: request.queries.map { _ in .allowed }, blockingEnabled: false) }
        var answers: [DNSBlockAnswer] = []
        for query in request.queries {
            guard !query.name.isEmpty, query.name.utf8.count <= 253 else {
                answers.append(.allowed)
                continue
            }
            let identity = queryIdentity.identity(forAuditToken: query.appAuditToken)
            guard
                let hit = await coordinator.dnsBlockDecision(
                    name: query.name, process: identity?.process, userID: identity?.userID,
                    loginSessionID: identity?.loginSessionID, bootID: bootID)
            else {
                answers.append(.allowed)
                continue
            }
            traffic?.recordRuleMatch(ruleID: hit.ruleID, userID: identity?.userID ?? 0)
            answers.append(DNSBlockAnswer(blocked: true, ruleID: hit.ruleID, groupID: hit.groupID))
        }
        return DNSBlockReply(answers: answers)
    }
    func dnsProxySettings() async throws -> Data {
        try beginOperation()
        defer { endOperation() }
        guard !closed, let proxySettings, let data = await proxySettings() else { throw ServiceReplyError.unavailable }
        return data
    }
    func sendDNSMetrics(_ report: DNSMetricsReport) async throws -> DNSTelemetryAck {
        try beginOperation()
        defer { endOperation() }
        guard !closed, let dnsTelemetry else { throw ServiceReplyError.unavailable }
        return await dnsTelemetry.ingestMetrics(report)
    }
    func sendDNSLogEntries(_ batch: DNSLogBatch) async throws -> DNSTelemetryAck {
        try beginOperation()
        defer { endOperation() }
        guard !closed, let dnsTelemetry else { throw ServiceReplyError.unavailable }
        guard batch.entries.count <= DNSLogBatch.maximumEntries else { throw ServiceReplyError.invalid("Too many entries") }
        return await dnsTelemetry.ingest(batch.entries, resolver: processResolver)
    }
    func observeDNS(_ envelope: DNSObservationEnvelope) async throws {
        try beginOperation()
        defer { endOperation() }
        guard !closed, let dns else { throw ServiceError.unauthorized }
        try await dns.record(envelope)
    }
    func activeDNSProfile() async throws -> ActiveDNSProfileReply {
        try beginOperation()
        defer { endOperation() }
        guard !closed else { throw ServiceError.stopped }
        guard let source = await coordinator.activeProfileProvider() else { throw ServiceReplyError.unavailable }
        let state = await source.activeProfileState()
        return ActiveDNSProfileReply(profileID: state.profileID, changedAt: state.changedAt)
    }
    func evaluate(_ envelope: ProviderFlowEnvelope) async throws -> ProviderEvaluation {
        try beginOperation()
        defer { endOperation() }
        guard !closed else { throw ServiceError.stopped }
        guard admitted.contains(envelope.id.uuidString) || admitted.count < 10_000 else { throw ServiceError.promptLimit }
        // Rule lifetimes are judged against the service's clock, never the filter's claim. The filter's time stays a measurement.
        let times = admissionTimes[envelope.id.uuidString] ?? (observed: envelope.observedAt, trusted: coordinator.currentTime)
        guard times.observed == envelope.observedAt else { throw ServiceError.flowIdentityConflict }
        let firstAdmission = admissionTimes[envelope.id.uuidString] == nil
        admissionTimes[envelope.id.uuidString] = times
        var resolved: ResolvedFlow
        do {
            resolved = try TrustedFlowResolver.resolve(
                AuditFlowInput(
                    id: envelope.id.uuidString, sourceAppAuditToken: envelope.sourceAppAuditToken,
                    sourceProcessAuditToken: envelope.sourceProcessAuditToken, direction: envelope.direction, transport: envelope.transport,
                    remoteAddress: envelope.remoteAddress, remotePort: envelope.remotePort, assertedHostname: envelope.assertedHostname,
                    timestamp: times.trusted))
        } catch {
            if firstAdmission { admissionTimes.removeValue(forKey: envelope.id.uuidString) }
            throw error
        }
        // DNS-correlated names are looked up by the service from the observing process's own cache scope.
        // A repeated admission reuses the first lookup so late DNS observations cannot change an admitted flow.
        if let previous = resolvedFlows[envelope.id.uuidString] {
            resolved.flow.verifiedHostnames = previous.flow.verifiedHostnames
        } else if let dns, let instance = resolved.flow.process.instanceID {
            resolved.flow.verifiedHostnames = await dns.verifiedHostnames(
                forAddress: resolved.flow.remoteAddress, processInstanceID: instance, userID: resolved.flow.userID)
        }
        // Token source for "until restart" rules; the service's own boot identity, never a provider claim.
        resolved.flow.bootID = bootID
        // Application change protection. The guard returns the same answer for a repeated admission of this flow.
        var assessment: ApplicationIdentityGuard.Assessment?
        if let guardian = coordinator.identityGuard {
            let helperToken = envelope.sourceProcessAuditToken.flatMap { $0 == envelope.sourceAppAuditToken ? nil : $0 }
            let found = await guardian.assess(
                flowID: envelope.id.uuidString, processToken: envelope.sourceAppAuditToken, processPath: resolved.flow.process.path,
                helperToken: helperToken, helperPath: resolved.flow.helper?.path)
            resolved.flow.process.storedRequirement = found.process
            if resolved.flow.helper != nil { resolved.flow.helper?.storedRequirement = found.helper }
            assessment = found
        }
        let evaluation: Evaluation
        do {
            evaluation = try await coordinator.evaluateProvider(resolved.flow, principal: resolved.principal, owner: owner, identityChange: assessment?.change)
        } catch {
            if !admitted.contains(envelope.id.uuidString) {
                if firstAdmission { admissionTimes.removeValue(forKey: envelope.id.uuidString) }
                await coordinator.identityGuard?.forget(flowID: envelope.id.uuidString)
            }
            throw error
        }
        guard !closed else {
            admissionTimes.removeValue(forKey: envelope.id.uuidString)
            await coordinator.retireProvider(flowID: envelope.id.uuidString, owner: owner)
            throw ServiceError.stopped
        }
        if case .pending = evaluation, let guardian = coordinator.identityGuard { await guardian.capture(flowID: envelope.id.uuidString) }
        admitted.insert(envelope.id.uuidString)
        resolvedFlows[envelope.id.uuidString] = resolved
        switch evaluation {
        case .pending: return ProviderEvaluation(state: .pending, decision: nil)
        case .decided(let result): return ProviderEvaluation(state: .decided, decision: result)
        }
    }
    func poll(_ id: String) async throws -> ProviderEvaluation {
        try beginOperation()
        defer { endOperation() }
        guard !closed, admitted.contains(id) else { throw ServiceError.unauthorized }
        let result = try await coordinator.providerDecision(for: id, owner: owner)
        guard !closed else { throw ServiceError.stopped }
        return ProviderEvaluation(state: result == nil ? .pending : .decided, decision: result)
    }
    func retire(_ id: String) async -> Bool {
        guard !closed else { return false }
        activeOperations += 1
        defer { endOperation() }
        guard admitted.remove(id) != nil else { return false }
        resolvedFlows.removeValue(forKey: id)
        admissionTimes.removeValue(forKey: id)
        reported.removeValue(forKey: id)
        cumulative.removeValue(forKey: id)
        await coordinator.retireProvider(flowID: id, owner: owner)
        return true
    }
    func report(_ report: ProviderReport) async throws {
        try beginOperation()
        defer { endOperation() }
        let id = report.flowID.uuidString
        let now = coordinator.currentTime
        guard !closed else { throw ServiceError.unauthorized }
        guard admitted.contains(id), let resolved = resolvedFlows[id], let observedAt = admissionTimes[id]?.observed else {
            verifier?.check(flowID: id, admitted: false, decided: nil, reported: report.disposition, at: now)
            Log.notice(.filter, "Provider report for an unknown flow refused")
            throw ServiceError.unauthorized
        }
        guard let history, report.disposition != .ask, report.observation.observedAt <= now,
            report.observation.observedAt >= observedAt
        else { throw ServiceError.unauthorized }
        let decision = try await coordinator.providerDecision(for: id, owner: owner)
        // Filter verification (setting): compare what the provider says it did with what the service decided.
        verifier?.check(flowID: id, admitted: true, decided: decision?.action, reported: report.disposition, at: now)
        // An allow report requires an actual allow decision; provider-side timeout/failure may deny.
        if report.disposition == .allow && decision?.action != .allow {
            Log.error(.filter, "Provider reported an allow without an allow decision")
            throw ServiceError.unauthorized
        }
        let descriptor: ConnectionDescriptor
        if let previous = reported[id] {
            guard previous.historicalVerdict == (report.disposition == .allow ? .allowed : .denied) else { throw ServiceError.flowIdentityConflict }
            descriptor = previous
        } else {
            let flow = resolved.flow
            descriptor = ConnectionDescriptor(
                flowID: id, userID: flow.userID, processInstanceID: flow.process.instanceID ?? resolved.primaryEvidence.subject.instanceID,
                executablePath: flow.process.path, remoteAddress: flow.remoteAddress, remotePort: flow.remotePort,
                verifiedHostnames: flow.verifiedHostnames ?? [], assertedHostname: flow.assertedHostname,
                transport: HistoryTransport(rawValue: flow.transport.rawValue) ?? .other,
                direction: flow.direction == .incoming ? .incoming : .outgoing, startedAt: observedAt,
                historicalVerdict: report.disposition == .allow ? .allowed : .denied,
                historicalRuleID: decision?.action == report.disposition ? decision?.ruleID : nil)
        }
        try await history.open(descriptor, now: now)
        reported[id] = descriptor
        try await history.observe(flowID: id, userID: resolved.flow.userID, report.observation, now: now)
        // Accepted by the history store, so counters did not regress. Feed the monitor statistics with the delta.
        let previous = cumulative[id] ?? TrafficCounter()
        let latest = report.observation.cumulative
        if latest.sent >= previous.sent, latest.received >= previous.received {
            cumulative[id] = latest
            traffic?.recordTraffic(
                userID: resolved.flow.userID, flowID: id, bytesIn: latest.received - previous.received,
                bytesOut: latest.sent - previous.sent, closed: report.observation.closed)
        }
        if decision?.hideFromMonitor == true { try await history.hide(flowID: id, userID: resolved.flow.userID, now: now) }
    }
    func close() async {
        guard !fullyClosed else { return }
        if closed {
            await withCheckedContinuation { closeWaiters.append($0) }
            return
        }
        closed = true
        if activeOperations > 0 { await withCheckedContinuation { operationWaiters.append($0) } }
        let ids = admitted
        admitted.removeAll()
        resolvedFlows.removeAll()
        admissionTimes.removeAll()
        reported.removeAll()
        cumulative.removeAll()
        for id in ids { await coordinator.retireProvider(flowID: id, owner: owner) }
        fullyClosed = true
        let ready = closeWaiters
        closeWaiters.removeAll()
        for continuation in ready { continuation.resume() }
    }
}

private final class ProviderEndpoint: NSObject, ProviderRPC, @unchecked Sendable {
    let session: ProviderSession
    let principal: AgentPrincipal
    init(session: ProviderSession, principal: AgentPrincipal) {
        self.session = session
        self.principal = principal
    }
    private func messageIsBound() -> Bool {
        guard let current = NSXPCConnection.current() else { return false }
        return current.effectiveUserIdentifier == principal.userID && "audit-session:\(current.auditSessionIdentifier)" == principal.sessionID
    }
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(messageIsBound()) }
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound(), payload.count <= 65_536, let value = try? JSONDecoder().decode(ProviderReport.self, from: payload) else {
            reply(false)
            return
        }
        Task {
            do {
                try await session.report(value)
                reply(true)
            } catch { reply(false) }
        }
    }
    func evaluate(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound(), payload.count <= 65_536 else {
            reply(nil, "Invalid provider request")
            return
        }
        let envelope: ProviderFlowEnvelope
        do { envelope = try JSONDecoder().decode(ProviderFlowEnvelope.self, from: payload) } catch {
            reply(nil, "Malformed provider request")
            return
        }
        Task {
            do { reply(try JSONEncoder().encode(await session.evaluate(envelope)), nil) } catch {
                Log.info(.filter, "Provider flow rejected")
                reply(nil, "Provider flow rejected")
            }
        }
    }
    func poll(flowID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound(), let id = UUID(uuidString: flowID), id.uuidString == flowID else {
            reply(nil, "Invalid flow identifier")
            return
        }
        Task {
            do { reply(try JSONEncoder().encode(await session.poll(flowID)), nil) } catch { reply(nil, "Flow not owned by this connection") }
        }
    }
    func retire(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound(), let id = UUID(uuidString: flowID), id.uuidString == flowID else {
            reply(false)
            return
        }
        Task { reply(await session.retire(flowID)) }
    }
    func activeDNSProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        Task {
            do { reply(try ConfigurationWire.encoder.encode(await session.activeDNSProfile()), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func dnsProxySettings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        Task {
            do { reply(try await session.dnsProxySettings(), nil) } catch { reply(nil, ServiceReplyError.wire(for: error)) }
        }
    }
    func dnsBlockDecisions(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 65_536, let request = try? ConfigurationWire.decoder.decode(DNSBlockRequest.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed block request").wire)
            return
        }
        Task {
            do { reply(try ConfigurationWire.encoder.encode(await session.dnsBlockDecisions(request)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func sendDNSMetrics(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 65_536, let report = try? ConfigurationWire.decoder.decode(DNSMetricsReport.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed metrics").wire)
            return
        }
        Task {
            do { reply(try ConfigurationWire.encoder.encode(await session.sendDNSMetrics(report)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func sendDNSLogEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        guard messageIsBound() else {
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard payload.count <= 524_288, let batch = try? ConfigurationWire.decoder.decode(DNSLogBatch.self, from: payload) else {
            reply(nil, ServiceReplyError.invalid("Malformed log entries").wire)
            return
        }
        Task {
            do { reply(try ConfigurationWire.encoder.encode(await session.sendDNSLogEntries(batch)), nil) } catch {
                reply(nil, ServiceReplyError.wire(for: error))
            }
        }
    }
    func observeDNS(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard messageIsBound(), payload.count <= 262_144, let envelope = try? JSONDecoder().decode(DNSObservationEnvelope.self, from: payload) else {
            reply(false)
            return
        }
        Task {
            do {
                try await session.observeDNS(envelope)
                reply(true)
            } catch { reply(false) }
        }
    }
}

/// Separate provider role; never expose this interface to the user-agent role.
public final class AuthenticatedProviderListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public let listener: NSXPCListener
    private let pin: PeerCodePin
    private let coordinator: PolicyCoordinator
    private let history: ConnectionHistoryStore?
    private let dns: DNSAttributionService?
    private let traffic: TrafficStatsHub?
    private let bootID: String?
    private let verifier: FilterVerifier?
    private let dnsTelemetry: DNSTelemetryHub?
    private let processResolver: any DNSProcessResolving
    private let proxySettings: (@Sendable () async -> Data?)?
    private let dnsBlockingEnabled: (@Sendable () async -> Bool)?
    private let queryIdentity: any DNSQueryIdentityResolving
    private let lock = NSLock()
    private var stopping = false
    private var connections: [ObjectIdentifier: (NSXPCConnection, ProviderSession)] = [:]
    /// - Parameter verifier: pass `ConfigurationService.filterVerifier` so the filter-verification setting takes effect.
    /// - Parameter proxySettings: the DNS proxy's stored settings (`ConfigurationService.dnsProxySettings`), served to the proxy at start.
    /// - Parameter dnsBlockingEnabled: the `dnsBlocking` setting (`{ await configuration.enforcedSettings().dnsBlocking }`); nil means on.
    public init(
        listener: NSXPCListener, pin: PeerCodePin, coordinator: PolicyCoordinator, history: ConnectionHistoryStore? = nil,
        dns: DNSAttributionService? = DNSAttributionService.makeDefault(),
        traffic: TrafficStatsHub? = nil, bootID: String? = BootIdentity.current(), verifier: FilterVerifier? = nil,
        dnsTelemetry: DNSTelemetryHub? = nil, processResolver: any DNSProcessResolving = AuditDNSProcessResolver(),
        proxySettings: (@Sendable () async -> Data?)? = nil,
        dnsBlockingEnabled: (@Sendable () async -> Bool)? = nil, queryIdentity: any DNSQueryIdentityResolving = TrustedDNSQueryIdentityResolver()
    ) {
        self.dnsBlockingEnabled = dnsBlockingEnabled
        self.queryIdentity = queryIdentity
        self.listener = listener
        self.pin = pin
        self.coordinator = coordinator
        self.history = history
        self.dns = dns
        self.traffic = traffic
        self.bootID = bootID
        self.verifier = verifier
        self.dnsTelemetry = dnsTelemetry
        self.processResolver = processResolver
        self.proxySettings = proxySettings
        super.init()
        listener.delegate = self
    }
    public func activate() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { return }
        listener.activate()
    }
    /// Initiates shutdown. Use awaited stop() to drain asynchronous reports before saving history.
    public func invalidate() {
        let entries = beginShutdown()
        for entry in entries {
            let session = entry.1
            Task { await session.close() }
        }
    }
    public func stop() async {
        let entries = beginShutdown()
        for entry in entries { await entry.1.close() }
    }
    private func beginShutdown() -> [(NSXPCConnection, ProviderSession)] {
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
        let session = ProviderSession(
            coordinator: coordinator, history: history, dns: dns, traffic: traffic, bootID: bootID, verifier: verifier, dnsTelemetry: dnsTelemetry,
            processResolver: processResolver, proxySettings: proxySettings,
            dnsBlockingEnabled: dnsBlockingEnabled, queryIdentity: queryIdentity)
        let id = ObjectIdentifier(connection)
        lock.lock()
        guard !stopping else {
            lock.unlock()
            return false
        }
        connections[id] = (connection, session)
        connection.setCodeSigningRequirement(pin.requirement)
        let principal = AgentPrincipal(userID: connection.effectiveUserIdentifier, sessionID: "audit-session:\(connection.auditSessionIdentifier)")
        connection.exportedInterface = NSXPCInterface(with: ProviderRPC.self)
        connection.exportedObject = ProviderEndpoint(session: session, principal: principal)
        connection.invalidationHandler = { [weak self] in
            Task {
                await session.close()
                self?.remove(id)
            }
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        lock.unlock()
        return true
    }
}
