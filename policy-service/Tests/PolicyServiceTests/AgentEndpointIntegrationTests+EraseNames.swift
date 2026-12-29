import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

/// Erasing the history leaves no list of looked-up names behind, also not in memory, except what the rules need.
extension AgentEndpointIntegrationTests {
    private func lookup(_ name: String, _ h: ServiceHarness, _ agent: NSXPCConnection) async throws -> ExplainedLookup? {
        let payload = try WireCoding.encoder.encode(ExplainRequest(host: name))
        return try await h.agentDecode(ExplainReply.self, agent) { $0.explain?(payload: payload, withReply: $1) }.lookup
    }
    private func logged(_ h: ServiceHarness, _ agent: NSXPCConnection) async throws -> DNSLogResult {
        let payload = try WireCoding.encoder.encode(DNSLogFilter())
        return try await h.agentDecode(DNSLogResult.self, agent) { $0.dnsLog?(payload: payload, limit: 100, withReply: $1) }
    }
    /// Tells the service what the DNS proxy tells it about one lookup: its log entry and the name behind it.
    private func lookUp(_ name: String, alias: String, _ h: ServiceHarness, _ provider: NSXPCConnection) async throws {
        var record = DNSLogRecord(time: Date(), name: name, queryType: "A", outcome: .answered)
        record.appAuditToken = h.token
        let batch = try WireCoding.encoder.encode(DNSLogBatch(entries: [record]))
        _ = try await h.providerCall(provider) { $0.sendDNSLogEntries(payload: batch, withReply: $1) }
        let query = DNSBlockQuery(name: name, queryType: 1, appAuditToken: h.token, aliases: [alias])
        let queries = try WireCoding.encoder.encode(DNSBlockRequest(queries: [query]))
        _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: queries, withReply: $1) }
    }

    @Test("the erase forgets the DNS log and the aliases seen, and both go on afterwards")
    func theEraseForgetsTheLookedUpNames() async throws {
        let h = try await ServiceHarness.make(dns: DNSTelemetryHub())
        defer { Task { await h.shutdown() } }
        let (agent, provider) = (h.connectAgent(), h.connectProvider())
        try await lookUp("www.shop.example", alias: "shop.cdn.example", h, provider)
        #expect(try await logged(h, agent).entries.map(\.name) == ["www.shop.example"])
        #expect(try await lookup("www.shop.example", h, agent)?.aliases == ["shop.cdn.example"])

        _ = try await erase(h, agent)
        let log = try await logged(h, agent)
        #expect(log.entries.isEmpty)
        #expect(log.lastSequence == 1, "a client that follows the log keeps its place")
        #expect(try await lookup("www.shop.example", h, agent)?.aliases == nil)

        try await lookUp("www.next.example", alias: "next.cdn.example", h, provider)
        #expect(try await logged(h, agent).entries.map(\.name) == ["www.next.example"])
        #expect(try await lookup("www.next.example", h, agent)?.aliases == ["next.cdn.example"])
        await h.shutdown()
    }

    @Test("a refused erase forgets no name")
    func aRefusedEraseForgetsNoName() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1], dns: DNSTelemetryHub())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        try await lookUp("www.shop.example", alias: "shop.cdn.example", h, h.connectProvider())
        await #expect(throws: ServiceReplyError.unauthorized) { _ = try await erase(h, agent) }
        #expect(try await logged(h, agent).entries.count == 1)
        #expect(try await lookup("www.shop.example", h, agent)?.aliases == ["shop.cdn.example"])
        await h.shutdown()
    }

    /// macOS answers from its own cache for up to a day, so a site looked up before the erase is not looked up again after it.
    @Test("a rule still finds its site after the erase")
    func aRuleStillFindsItsSiteAfterTheErase() async throws {
        let site = Rule(id: "site", action: .allow, destination: Destination(.host, "www.shop.example"))
        let h = try await ServiceHarness.make(rules: [site])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let answers = [
            ("www.shop.example", DNSPacketFixture.cname("www.shop.example", "shop.cdn.example")),
            ("shop.cdn.example", DNSPacketFixture.a("shop.cdn.example", [192, 0, 2, 9]))
        ]
        for (name, record) in answers {
            let query = DNSPacketFixture.query(name)
            let seen = DNSObservationEnvelope(
                appAuditToken: h.token, query: query, response: DNSPacketFixture.response(to: query, answers: [record]), resolverHost: "192.0.2.53",
                resolverAddress: "192.0.2.53", resolverPort: 53, resolverTransport: .udp)
            let payload = try WireCoding.encoder.encode(seen)
            _ = try await h.providerCall(provider) { proxy, reply in proxy.observeDNS(payload: payload) { reply(Data([$0 ? 1 : 0]), nil) } }
        }
        func ruleOfAConnection() async throws -> String? {
            let flow = ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: h.token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                assertedHostname: "www.shop.example", observedAt: Date())
            let payload = try WireCoding.encoder.encode(flow)
            let reply = try await h.providerCall(provider) { $0.evaluate(payload: payload, withReply: $1) }
            return try WireCoding.decoder.decode(ProviderEvaluation.self, from: reply).decision?.ruleID
        }
        #expect(try await ruleOfAConnection() == "site")
        _ = try await erase(h, h.connectAgent())
        #expect(try await ruleOfAConnection() == "site")
        await h.shutdown()
    }
}
