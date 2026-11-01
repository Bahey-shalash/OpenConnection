import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

private final class FakeProcesses: DNSProcessResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [Data: DNSProcessInfo] = [:]
    func set(_ token: Data, _ info: DNSProcessInfo) {
        lock.lock()
        table[token] = info
        lock.unlock()
    }
    func resolve(_ token: Data) -> DNSProcessInfo? {
        lock.lock()
        defer { lock.unlock() }
        return table[token]
    }
}
private final class PushRecorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DNSPush] = []
    private let signal = EventSignal()
    func serviceDidChange(payload: Data) {}
    func dnsDidUpdate(payload: Data) {
        guard let value = try? WireCoding.decoder.decode(DNSPush.self, from: payload) else { return }
        lock.lock()
        stored.append(value)
        lock.unlock()
        signal.notify()
    }
    /// True once the pushes received satisfy `condition` (checked at every push), false after five seconds without.
    func waitFor(_ condition: @escaping @Sendable (PushRecorder) -> Bool) async -> Bool { await signal.wait { [unowned self] in condition(self) } }
    var pushes: [DNSPush] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    var entries: [DNSLogEntry] { pushes.flatMap(\.entries) }
}

/// The DNS hub between the provider and the agent over real code-pinned anonymous XPC: pushes, queries, and the calls without a hub.
@Suite(.tags(.integration))
struct DNSTelemetryHubIntegrationTests {
    private let me = geteuid()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(
        _ name: String, _ outcome: DNSLogOutcome = .answered, at: Date? = nil, resolver: String? = "9.9.9.9:853", role: DNSResolverRole = .primary,
        proto: DNSResolverTransport? = .tls
    ) -> DNSLogRecord {
        DNSLogRecord(
            time: at ?? t0, name: name, queryType: "A", outcome: outcome, resolverRole: role, resolver: resolver, dnsProtocol: proto, responseCode: 0,
            answerSummary: "A 192.0.2.1", latencyMilliseconds: 12)
    }

    @Test("metrics and entries go from the provider to the agent with pushes and queries")
    func providerToAgentOverRealXPCWithPushAndQueries() async throws {
        let processes = FakeProcesses()
        let dns = DNSTelemetryHub(capacity: 50)
        let h = try await ServiceHarness.make(dns: dns, processResolver: processes)
        defer { Task { await h.shutdown() } }
        let other: UInt32 = me &+ 1
        let otherToken = Data(repeating: 9, count: AuditProcessIdentity.auditTokenByteCount)
        processes.set(h.token, DNSProcessInfo(path: h.executablePath, userID: me))
        processes.set(otherToken, DNSProcessInfo(path: "/usr/bin/other", userID: other))
        let recorder = PushRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let provider = h.connectProvider()

        // subscribe first: the reply holds the starting point
        let reply = try await h.agentDecode(DNSSubscriptionReply.self, agent) { proxy, done in
            proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription())) ?? Data(), withReply: done)
        }
        #expect(reply.lastLogSequence == 0)
        #expect(reply.capacity == 50)
        #expect(reply.metrics.report == nil)

        // the proxy reports metrics and entries over the provider role
        let report = DNSMetricsReport(
            summaryMetrics: DNSSummaryMetrics(creationDate: Date(), queryCount: 7, answeredCount: 6, failureCount: 1),
            primaryResolverMetrics: DNSResolverMetrics(creationDate: Date(), endpoint: "9.9.9.9:853", dnsProtocol: .tls, completionCount: 6, successCount: 6))
        let metricsAck = try await h.providerCall(provider) {
            $0.sendDNSMetrics(payload: (try? WireCoding.encoder.encode(report)) ?? Data(), withReply: $1)
        }
        #expect(try WireCoding.decoder.decode(DNSTelemetryAck.self, from: metricsAck).loggingActive, "a subscriber is watching")
        var mine = record("mine.example")
        mine.appAuditToken = h.token
        var theirs = record("theirs.example", .timeout)
        theirs.appAuditToken = otherToken
        var anonymous = record("anon.example")
        anonymous.appAuditToken = nil
        let batch = DNSLogBatch(entries: [mine, theirs, anonymous])
        let logAck = try await h.providerCall(provider) {
            $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(batch)) ?? Data(), withReply: $1)
        }
        #expect(try WireCoding.decoder.decode(DNSTelemetryAck.self, from: logAck).accepted == 3)

        // metrics query
        let snapshot = try await h.agentDecode(DNSMetricsSnapshot.self, agent) { proxy, done in proxy.dnsMetrics?(withReply: done) }
        #expect(snapshot.report?.summaryMetrics.queryCount == 7)
        #expect(snapshot.report?.primaryResolverMetrics?.dnsProtocol == .tls)
        #expect(!snapshot.stale)

        // log query: own entry only, with the service's facts attached
        let result = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(DNSLogFilter())) ?? Data(), limit: 100, withReply: done)
        }
        #expect(result.entries.map(\.name) == ["mine.example"])
        #expect(result.entries.first?.process == h.executablePath)
        #expect(result.entries.first?.userID == me)
        #expect(result.lastSequence == 3)

        // the push carried the same visible entry and the metrics
        let pushed = await recorder.waitFor { recorder in recorder.entries.count == 1 && recorder.pushes.contains { $0.metrics?.report != nil } }
        #expect(pushed)
        #expect(recorder.entries.map(\.name) == ["mine.example"])
        #expect(recorder.pushes.first { !$0.entries.isEmpty }?.lastLogSequence == 3)

        // others: refused by default even when asked; allowed once the setting is off and the caller is an administrator
        var filter = DNSLogFilter()
        filter.includeOtherUsers = true
        let asked = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(filter)) ?? Data(), limit: 100, withReply: done)
        }
        #expect(asked.entries.map(\.name) == ["mine.example"])
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let everyone = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(filter)) ?? Data(), limit: 100, withReply: done)
        }
        #expect(everyone.entries.map(\.name) == ["mine.example", "theirs.example", "anon.example"])

        // bad requests
        await #expect(throws: ServiceReplyError.invalid("Malformed request")) {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsLog?(payload: Data("{".utf8), limit: 10, withReply: done) }
        }
        await #expect(throws: ServiceReplyError.invalid("Limit must be 1...1000")) {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsLog?(payload: Data("{}".utf8), limit: 0, withReply: done) }
        }
        await #expect(throws: ServiceReplyError.invalid("Malformed log entries")) {
            _ = try await h.providerCall(provider) { $0.sendDNSLogEntries(payload: Data("nope".utf8), withReply: $1) }
        }
        let tooMany = DNSLogBatch(entries: Array(repeating: mine, count: DNSLogBatch.maximumEntries + 1))
        await #expect(throws: ServiceReplyError.invalid("Too many entries")) {
            _ = try await h.providerCall(provider) { $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(tooMany)) ?? Data(), withReply: $1) }
        }

        // unsubscribing stops pushes
        let off = try await h.agentCall(agent) { proxy, done in proxy.unsubscribeFromDNS?(withReply: { done(Data([$0 ? 1 : 0]), nil) }) }
        #expect(off == Data([1]))
        let seen = recorder.pushes.count
        _ = try await h.providerCall(provider) {
            $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(DNSLogBatch(entries: [mine]))) ?? Data(), withReply: $1)
        }
        // The ingest that would have pushed has finished; a round trip on the agent connection lets any push it sent arrive first.
        try await h.barrier(agent)
        #expect(recorder.pushes.count == seen)
        await h.shutdown()
    }

    @Test("without a hub the calls answer unavailable and the subscription is dropped with the connection")
    func withoutAHubTheCallsAnswerUnavailableAndTheSubscriptionIsDroppedWithTheConnection() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        await #expect(throws: ServiceReplyError.unavailable) {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsMetrics?(withReply: done) }
        }
        do {
            _ = try await h.providerCall(provider) { $0.sendDNSMetrics(payload: Data("{}".utf8), withReply: $1) }
            Issue.record("failed")
        } catch let error as ServiceReplyError { #expect(error == .unavailable || error == .invalid("Malformed metrics")) }
        await h.shutdown()

        let dns = DNSTelemetryHub()
        let withHub = try await ServiceHarness.make(dns: dns)
        let connection = withHub.connectAgent(receiver: PushRecorder())
        _ = try await withHub.agentCall(connection) { proxy, done in
            proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription())) ?? Data(), withReply: done)
        }
        #expect(dns.subscriberCount == 1)
        // an empty interest is refused
        await #expect(throws: ServiceReplyError.invalid("Nothing to subscribe to")) {
            _ = try await withHub.agentCall(connection) { proxy, done in
                proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription(metrics: false, log: false))) ?? Data(), withReply: done)
            }
        }
        connection.invalidate()
        let dropped = await waitForTeardown { dns.subscriberCount == 0 }
        #expect(dropped)
        await withHub.shutdown()
    }
}
