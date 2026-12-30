import Foundation
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import Synchronization
import Testing

@testable import DaemonHost

extension DaemonRuntimeIntegrationTests {
    @Test("DNS telemetry flows from the provider role to the agents through the host")
    func dnsTelemetryFlowsFromTheProviderRoleToTheAgentsThroughTheHost() async throws {
        let h = try await geoHost()
        defer { Task { try? await h.runtime.stop() } }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let provider = connection(h.listeners.provider.endpoint, h.listeners.providerPin, ProviderRPC.self)
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer {
            agent.invalidate()
            provider.invalidate()
        }
        func providerCall<T: Decodable>(_ type: T.Type, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> T {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                guard let proxy = provider.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? ProviderRPC else {
                    return continuation.resume(throwing: ServiceReplyError.unavailable)
                }
                send(proxy) { data, error in
                    if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
                }
            }
            return try WireCoding.decoder.decode(type, from: data)
        }
        var record = DNSLogRecord(
            time: h.clock.now, appAuditToken: token, name: "host.example", queryType: "A", outcome: .answered, resolverRole: .primary, resolver: "9.9.9.9:853",
            dnsProtocol: .tls)
        record.answerSummary = "A 192.0.2.1"
        let batch = try WireCoding.encoder.encode(DNSLogBatch(entries: [record]))
        let metrics = try WireCoding.encoder.encode(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: h.clock.now, queryCount: 1)))
        // nobody watches: the ack says so, and the log request below switches it on
        let first = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSMetrics(payload: metrics, withReply: $1) }
        #expect(!first.loggingActive)
        let empty = try await agentCall(DNSLogResult.self, agent) {
            $0.dnsLog?(payload: (try? WireCoding.encoder.encode(DNSLogFilter())) ?? Data(), limit: 10, withReply: $1)
        }
        #expect(empty.entries.isEmpty)
        let second = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSMetrics(payload: metrics, withReply: $1) }
        #expect(second.loggingActive)
        let accepted = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSLogEntries(payload: batch, withReply: $1) }
        #expect(accepted.accepted == 1)
        let log = try await agentCall(DNSLogResult.self, agent) {
            $0.dnsLog?(payload: (try? WireCoding.encoder.encode(DNSLogFilter())) ?? Data(), limit: 10, withReply: $1)
        }
        #expect(log.entries.map(\.name) == ["host.example"])
        #expect(log.entries.first?.userID == geteuid())
        let snapshot = try await agentCall(DNSMetricsSnapshot.self, agent) { $0.dnsMetrics?(withReply: $1) }
        #expect(snapshot.report?.summaryMetrics.queryCount == 1)
        #expect(h.runtime.dnsTelemetry.entryCount == 1)
        // a restart of the service empties it: nothing is persisted
        try await h.runtime.stop()
        let filesLeft = try FileManager.default.contentsOfDirectory(atPath: h.folder.path)
        #expect(!filesLeft.contains { $0.localizedCaseInsensitiveContains("dns") }, "\(filesLeft)")
    }

    /// Without it an allowed site stays blocked for up to a minute, because macOS goes on giving out the proxy's old answer.
    @Test("macOS's name cache is emptied when the DNS proxy comes on and when it says that it took over changed rules")
    func changedRulesEmptyTheSystemsNameCache() async throws {
        let emptied = EmptiedCaches()
        let h = try await geoHost(forgetSystemNames: { emptied.count.withLock { $0 += 1 } })
        defer { Task { try? await h.runtime.stop() } }
        let provider = connection(h.listeners.provider.endpoint, h.listeners.providerPin, ProviderRPC.self)
        defer { provider.invalidate() }
        for (revision, expected) in [(nil, 1), ("one", 1), ("two", 2), ("two", 2)] as [(String?, Int)] {
            let report = DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: h.clock.now), followedBlockingRevision: revision)
            let payload = try WireCoding.encoder.encode(report)
            let answered: Bool = try await withCheckedThrowingContinuation { continuation in
                let proxy = provider.remoteObjectProxyWithErrorHandler { continuation.resume(throwing: $0) } as? ProviderRPC
                proxy?.sendDNSMetrics(payload: payload) { data, _ in continuation.resume(returning: data != nil) }
            }
            #expect(answered)
            #expect(emptied.count.withLock { $0 } == expected, "after \(revision ?? "no revision")")
        }
    }
    private final class EmptiedCaches: Sendable { let count = Mutex(0) }
}
