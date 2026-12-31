import Foundation
import PolicyCore
import PolicyWire

/// The DNS proxy's calls on a provider connection (SRP-SVC-05): block decisions, telemetry, DNS observations for attribution, the
/// active profile and the proxy's settings. None of them touches the flow state, so the handler keeps none; it shares the
/// connection's operation gate with the flow session, so closing the connection drains its calls too.
struct ProviderDNSHandler: Sendable {
    /// What the handler reads and feeds, the same for every connection of the listener.
    struct Services: Sendable {
        let policy: any DNSPolicyReading
        let attribution: DNSAttributionService?
        let telemetry: DNSTelemetryHub?
        let traffic: TrafficStatsHub?
        let bootID: String?
        let processResolver: any DNSProcessResolving
        let queryIdentity: any DNSQueryIdentityResolving
        /// The DNS proxy's stored settings, served to the proxy at start and after a change.
        let proxySettings: (@Sendable () async -> Data?)?
        /// The `dnsBlocking` setting; nil means on.
        let dnsBlockingEnabled: (@Sendable () async -> Bool)?
    }
    let services: Services
    let gate: ListenerOperationGate
    /// The connection these calls come from.
    let owner: UUID

    /// One decision per query. The asking process is resolved here from its audit token with the filter's own resolver; a token that
    /// cannot be resolved is treated as an unknown process, so only rules that name no process apply. Blocked answers count once in the
    /// rule usage, and are kept in the history like a blocked connection. Names that are not plain hostnames are never blocked.
    func dnsBlockDecisions(_ request: DNSBlockRequest) async throws -> DNSBlockReply {
        try await gated {
            guard (1...DNSBlockRequest.maximumQueries).contains(request.queries.count) else { throw ServiceReplyError.invalid("Query count") }
            guard await services.dnsBlockingEnabled?() ?? true else {
                return DNSBlockReply(answers: request.queries.map { _ in .allowed }, blockingEnabled: false)
            }
            var answers: [DNSBlockAnswer] = []
            for query in request.queries { answers.append(await answer(query)) }
            return DNSBlockReply(answers: answers)
        }
    }
    private func answer(_ query: DNSBlockQuery) async -> DNSBlockAnswer {
        guard !query.name.isEmpty, Self.fitsDNS(query.name) else { return .allowed }
        let identity = services.queryIdentity.identity(forAuditToken: query.appAuditToken)
        guard
            let hit = await services.policy.dnsBlockDecision(
                name: query.name, aliases: query.aliases.map { $0.prefix(DNSBlockQuery.maximumAliases).filter(Self.fitsDNS) },
                process: identity?.process, userID: identity?.userID, loginSessionID: identity?.loginSessionID, bootID: services.bootID)
        else { return .allowed }
        await record(hit, name: query.name, for: identity)
        return DNSBlockAnswer(blocked: true, ruleID: hit.ruleID, groupID: hit.groupID, alias: hit.alias)
    }
    /// Whether DNS allows a name this long. The proxy writes a byte that is no letter or digit as `\DDD`, which is one byte of the name.
    private static func fitsDNS(_ name: String) -> Bool {
        let maximum = HostnameNormalizer.maximumNameBytes
        let written = name.utf8.count
        return written <= 4 * maximum && written - 3 * name.utf8.count { $0 == UInt8(ascii: "\\") } <= maximum
    }
    private func record(_ hit: DNSBlockDecision, name: String, for identity: DNSQueryIdentity?) async {
        guard let traffic = services.traffic else { return }
        let name = name.lowercased()
        let userID = identity?.userID ?? 0
        if let identity, await services.policy.hidesLookup(of: name, by: identity, bootID: services.bootID) {
            return traffic.recordRuleMatch(ruleID: hit.ruleID, userID: userID)
        }
        traffic.recordBlockedLookup(BlockedLookup(name: name, ruleID: hit.ruleID, processPath: identity?.process.path ?? "", userID: userID))
    }
    func dnsProxySettings() async throws -> Data {
        try await gated {
            guard let proxySettings = services.proxySettings, let data = await proxySettings() else { throw ServiceReplyError.unavailable }
            return data
        }
    }
    func sendDNSMetrics(_ report: DNSMetricsReport) async throws -> DNSTelemetryAck {
        try await gated {
            guard let telemetry = services.telemetry else { throw ServiceReplyError.unavailable }
            var ack = await telemetry.ingestMetrics(report)
            ack.blockingRevision = await blockingRevision()
            return ack
        }
    }
    private func blockingRevision() async -> String {
        await services.dnsBlockingEnabled?() ?? true ? await services.policy.dnsBlockingRevision.uuidString : "off"
    }
    func sendDNSLogEntries(_ batch: DNSLogBatch) async throws -> DNSTelemetryAck {
        try await gated {
            guard let telemetry = services.telemetry else { throw ServiceReplyError.unavailable }
            guard batch.entries.count <= DNSLogBatch.maximumEntries else { throw ServiceReplyError.invalid("Too many entries") }
            return await telemetry.ingest(batch.entries, resolver: services.processResolver)
        }
    }
    func observeDNS(_ envelope: DNSObservationEnvelope) async throws {
        try await gated {
            guard let attribution = services.attribution else { throw ServiceError.unauthorized }
            try await attribution.record(envelope)
        }
    }
    func activeDNSProfile() async throws -> ActiveDNSProfileReply {
        try await gated {
            guard let source = await services.policy.activeProfileProvider() else { throw ServiceReplyError.unavailable }
            let state = await source.activeProfileState()
            var reply = ActiveDNSProfileReply(profileID: state.profileID, changedAt: state.changedAt, settingsRevision: await source.settingsRevision())
            if let watchCount = services.telemetry?.watchCount {
                let settings = reply.settingsRevision.map(String.init) ?? "-"
                // The profile comes last: its name is the only part that may contain anything.
                reply.stateID = "\(settings) \(watchCount) \(await blockingRevision()) \(state.profileID.map { "=" + $0 } ?? "none")"
            }
            return reply
        }
    }
    /// The state once it is another than `known`, held open until then. Like the filter's open calls it stays outside the operation gate,
    /// which waits for every admitted call: the close ends this one itself (`ProviderFlowSession.close`).
    func nextDNSState(after known: String) async throws -> ActiveDNSProfileReply {
        guard let news = services.telemetry?.proxyNews else { throw ServiceReplyError.unavailable }
        while true {
            let count = news.count
            let reply = try await activeDNSProfile()
            guard reply.stateID == known else { return reply }
            // Ended without news: by the close, which the next look refuses, or by a second call, which this one leaves the wait to.
            guard await news.wait(past: count, for: owner, isOpen: { [gate] in !gate.isClosed }) else { return try await activeDNSProfile() }
        }
    }

    /// Runs `body` as one admitted operation of the connection, or refuses with `stopped` once the connection is closing.
    private func gated<Result>(_ body: () async throws -> Result) async throws -> Result {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        return try await body()
    }
}
