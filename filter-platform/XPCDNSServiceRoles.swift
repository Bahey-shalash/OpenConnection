import Foundation
import Network
import PolicyWire
import ProcessIdentityBoundary
import DNSProxyCore

// The requests the DNS proxy makes over its service channel (XPCDNSObservationSink.swift), one role each (SRP-PLAT-02). Each owns its
// payload encoding, its size cap and its reply decoding; the channel owns the connection, the handshake and the deadline.

// MARK: Attribution

extension XPCDNSObservationSink {
    static func envelope(_ observation: DNSExchangeObservation) -> DNSObservationEnvelope? {
        guard observation.appAuditToken.count == AuditProcessIdentity.auditTokenByteCount else { return nil }
        let host = observation.resolver.host
        let numeric = IPv4Address(host) != nil || IPv6Address(host) != nil
        // The configured transport is reported even when UDP later fell back to TCP inside the
        // resolver; attribution compares a lookup with itself, so the label is informational.
        return DNSObservationEnvelope(
            appAuditToken: observation.appAuditToken, query: observation.query, response: observation.response,
            resolverHost: host, resolverAddress: numeric ? host : nil,
            resolverPort: observation.resolver.port, resolverTransport: DNSResolverTransport(observation.resolver.kind))
    }

    /// `ProviderRPC.observeDNS`: one completed exchange, at most 262,144 bytes, within the request timeout.
    func record(_ observation: DNSExchangeObservation) async -> Bool {
        guard let envelope = Self.envelope(observation), let payload = try? WireCoding.encoder.encode(envelope), payload.count <= 262_144 else { return false }
        answers.keep(envelope, at: clock.elapsed())
        guard let connection = await connectionAfterHandshake() else {
            answers.passOn(payload)
            return false
        }
        return await exchange(connection) { $0.observeDNS(payload: payload, withReply: $1) }
    }
}

// MARK: Active profile

extension XPCDNSObservationSink {
    /// Asks the service which profile is active and whether its settings changed. Any failure (service down, handshake not finished, refused, malformed answer)
    /// throws, so the watcher keeps the last known profile; an answer of nil means the service says no profile is active.
    func currentState() async throws -> DNSServiceState {
        try Self.state(from: await call(timeout: max(profileTimeout, 0.2)) { proxy, reply in proxy.activeDNSProfile(withReply: reply) })
    }
    /// How long the proxy waits for news before it asks from the start, in case a change was not announced.
    static let longestWait: TimeInterval = 300
    /// `ProviderRPC.nextDNSState`: leaves the call open until the service has something new. A connection that ends, ends it too.
    func nextState(after stateID: String) async throws -> DNSServiceState {
        try Self.state(
            from: await call(timeout: Self.longestWait, tolerance: Self.longestWait / 10) { proxy, reply in
                proxy.nextDNSState(stateID: stateID, withReply: reply)
            })
    }
    private static func state(from data: Data?) throws -> DNSServiceState {
        guard let data, let reply = try? WireCoding.decoder.decode(ActiveDNSProfileReply.self, from: data) else { throw DNSProxyError.serviceUnavailable }
        return DNSServiceState(activeProfile: reply.profileID, settingsRevision: reply.settingsRevision, stateID: reply.stateID)
    }
}

// MARK: Stored settings

extension XPCDNSObservationSink: DNSStoredSettingsSource {
    /// The proxy settings the app stored with the service (`ProviderRPC.dnsProxySettings`), as the dictionary `DNSProxySettings`
    /// parses. Throws when the service cannot be reached or has none; the caller retries or refuses to start.
    func storedProxySettings() async throws -> [String: Any] {
        guard let data = await call(timeout: max(profileTimeout, 0.2), { proxy, reply in proxy.dnsProxySettings(withReply: reply) }),
            data.count <= ConfigurationWire.maximumSettingsBytes, let dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { throw DNSProxyError.serviceUnavailable }
        return dictionary
    }
}

// MARK: DNS dashboard and log

extension XPCDNSObservationSink {
    func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? {
        guard let payload = try? WireCoding.encoder.encode(report), payload.count <= 65_536 else { return nil }
        return await telemetryCall { proxy, reply in proxy.sendDNSMetrics(payload: payload, withReply: reply) }
    }
    func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? {
        guard let payload = try? WireCoding.encoder.encode(batch) else { return nil }
        guard payload.count > 524_288 else { return await telemetryCall { proxy, reply in proxy.sendDNSLogEntries(payload: payload, withReply: reply) } }
        // Long names with odd bytes take a lot of room. They must not keep the other lookups out of the log.
        let half = batch.entries.count / 2
        guard half > 0, let first = await sendLogEntries(DNSLogBatch(entries: Array(batch.entries[..<half]))) else { return nil }
        guard var ack = await sendLogEntries(DNSLogBatch(entries: Array(batch.entries[half...]))) else { return first }
        ack.accepted += first.accepted
        return ack
    }

    /// Any failure answers nil and the data is dropped, never queued.
    private func telemetryCall(_ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> DNSTelemetryAck? {
        guard let data = await call(timeout: max(profileTimeout, 0.2), send) else { return nil }
        return try? WireCoding.decoder.decode(DNSTelemetryAck.self, from: data)
    }
}

// MARK: DNS blocking

extension XPCDNSObservationSink {
    /// Deadline of one blocking request. The gate's own deadline is the same, so a slow service costs the query at most this long.
    static let blockRequestTimeout: TimeInterval = 0.15

    /// `ProviderRPC.dnsBlockDecisions`: the service resolves each token to the process itself; the proxy sends names and tokens only.
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        let unavailable = [DNSBlockCheckResult](repeating: .unavailable, count: queries.count)
        guard !queries.isEmpty, queries.count <= DNSBlockRequest.maximumQueries,
            let payload = try? WireCoding.encoder.encode(DNSBlockRequest(queries: queries)), payload.count <= 65_536,
            let data = await call(timeout: Self.blockRequestTimeout, { proxy, reply in proxy.dnsBlockDecisions(payload: payload, withReply: reply) }),
            let reply = try? WireCoding.decoder.decode(DNSBlockReply.self, from: data), reply.answers.count == queries.count
        else { return unavailable }
        return reply.answers.map { answer in
            guard answer.blocked else { return .allowed }
            guard let rule = answer.ruleID else { return .allowed }
            return .blocked(DNSBlockVerdict(ruleID: rule, groupID: answer.groupID, alias: answer.alias))
        }
    }
}
