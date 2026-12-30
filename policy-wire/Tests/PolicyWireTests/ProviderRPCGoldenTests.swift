import Testing
import Foundation
import PolicyCore
import PolicyWireTestSupport
import SharedTestSupport
import PolicyWire

/// Golden payloads of the provider role (`ProviderRPC`). Every call uses `WireCoding` (ISO 8601 dates); before wave 3 `evaluate`, `poll`,
/// `report` and `observeDNS` used a plain `JSONEncoder` with dates as seconds since 1 January 2001 (CC-SVC-06).
struct ProviderRPCGoldenTests {
    private typealias F = WireGoldenFixtures
    private let topic = "ProviderRPC"

    @discardableResult
    private func expectWire<T: Codable>(_ value: T, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> String
    {
        try GoldenFile.expectCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, filePath: filePath, sourceLocation: sourceLocation)
    }

    private var envelope: ProviderFlowEnvelope {
        ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, sourceProcessAuditToken: F.otherAuditToken, direction: .outgoing, transport: .udp,
            remoteAddress: "2001:db8::1", remotePort: 53, assertedHostname: "example.com", observedAt: F.date)
    }

    /// Pins invariants.md X11, X33 and D52: the flow envelope uses `WireCoding`, `observedAt` is ISO 8601, tokens are base64.
    @Test("the flow envelope is written with the wire coder")
    func flowEnvelopeUsesTheWireCoder() throws {
        let text = try expectWire(envelope, "ProviderFlowEnvelope")
        #expect(text.contains(#""observedAt":"\#(F.isoDate)""#), "\(text)")
        #expect(text.contains(#""version":\#(WireVersion.provider)"#), "\(text)")
        #expect(text.contains(#""sourceAppAuditToken":"\#(F.auditToken.base64EncodedString())""#))
        #expect(text.contains(#""id":"00000000-0000-4000-8000-0000000000F1""#), "flow IDs travel as upper-case UUID strings")
        // A plain decoder cannot read these bytes, so a client on the old coder fails instead of shifting the date.
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ProviderFlowEnvelope.self, from: Data(text.utf8)) }
        // An ICMP flow carries no port: the key is left out.
        let icmp = ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, direction: .incoming, transport: .icmp, remoteAddress: "192.0.2.1", observedAt: F.date)
        #expect(try !expectWire(icmp, "ProviderFlowEnvelopeICMP").contains("remotePort"))
        // The protocol number is new since 30 December 2026: absent from an older filter, and an older service passes over it.
        #expect(icmp.protocolNumber == nil)
        var raw = icmp
        raw.transport = .other
        raw.protocolNumber = 47
        #expect(try expectWire(raw, "ProviderFlowEnvelopeRawProtocol").contains(#""protocolNumber":47"#))
    }

    /// Pins invariants.md X33: an unknown direction or transport makes the envelope undecodable ("Malformed provider request").
    @Test("unknown direction or transport is not an envelope")
    func unknownDirectionOrTransportIsNotAnEnvelope() throws {
        let committed = String(decoding: try WireCoding.encoder.encode(envelope), as: UTF8.self)
        for (from, to) in [(#""direction":"outgoing""#, #""direction":"sideways""#), (#""transport":"udp""#, #""transport":"sctp""#)] {
            let damaged = committed.replacingOccurrences(of: from, with: to)
            #expect(damaged != committed)
            #expect(throws: (any Error).self, "\(to)") { try WireCoding.decoder.decode(ProviderFlowEnvelope.self, from: Data(damaged.utf8)) }
        }
    }

    /// Pins invariants.md X11 (evaluate and poll replies).
    @Test("the evaluation replies match their goldens")
    func evaluationReplies() throws {
        try expectWire(ProviderEvaluation(state: .pending, decision: nil), "ProviderEvaluationPending")
        try expectWire(ProviderEvaluation(state: .decided, decision: F.decision), "ProviderEvaluationDecided")
    }

    /// Pins invariants.md X11 and X35 (the report payload: cumulative counters and an ISO 8601 date).
    @Test("the report matches its golden, with an ISO 8601 date")
    func report() throws {
        let report = ProviderReport(
            flowID: F.flowUUID, disposition: .allow, observation: TrafficObservation(sequence: 2, observedAt: F.date, sent: 100, received: 200, closed: true))
        let text = try expectWire(report, "ProviderReport")
        #expect(text.contains(#""observedAt":"\#(F.isoDate)""#), "\(text)")
    }

    /// Pins invariants.md X11 (the DNS observation of `observeDNS`).
    @Test("the DNS observation matches its golden")
    func dnsObservation() throws {
        let observation = DNSObservationEnvelope(
            appAuditToken: F.auditToken, query: Data([0x12, 0x34, 0x01, 0x00]), response: Data([0x12, 0x34, 0x81, 0x80]), resolverHost: "dns.example",
            resolverAddress: "192.0.2.53", resolverPort: 853, resolverTransport: .tls)
        try expectWire(observation, "DNSObservationEnvelope")
    }

    /// Pins invariants.md X11 and X41: the calls added later, also in `WireCoding`.
    @Test("the provider calls added later match their goldens")
    func laterProviderCalls() throws {
        let profile = try expectWire(ActiveDNSProfileReply(profileID: "work", changedAt: F.date), "ActiveDNSProfileReply")
        #expect(profile.contains(#""changedAt":"\#(F.isoDate)""#))
        try expectWire(ActiveDNSProfileReply(profileID: "work", changedAt: F.date, settingsRevision: 3), "ActiveDNSProfileReplySettings")
        try expectWire(ActiveDNSProfileReply(profileID: nil, settingsRevision: 3, stateID: "state-1"), "ActiveDNSProfileReplyState")
        try expectWire(F.metricsReport, "DNSMetricsReport")
        var running = F.metricsReport
        running.settingsFingerprint = "0f1e2d"
        try expectWire(running, "DNSMetricsReportSettings")
        let record = DNSLogRecord(
            time: F.date, appAuditToken: F.auditToken, name: "tracker.example", queryType: "AAAA", outcome: .blocked, resolverRole: .none, channel: .tcp,
            route: .profile, responseCode: 0, answerSummary: "::", latencyMilliseconds: 0.5, ruleID: "rule-1", groupID: "group-1")
        try expectWire(DNSLogBatch(entries: [record]), "DNSLogBatch")
        try expectWire(DNSTelemetryAck(loggingActive: true, accepted: 1), "DNSTelemetryAck")
        try expectWire(DNSTelemetryAck(loggingActive: false, accepted: 0, blockingRevision: "revision-1"), "DNSTelemetryAckMetrics")
        try expectWire(DNSTelemetryAck(loggingActive: false, accepted: 0, blockingRevision: "revision-1", isWatched: false), "DNSTelemetryAckWatched")
        try expectWire(
            DNSBlockRequest(queries: [DNSBlockQuery(name: "tracker.example", queryType: 1, appAuditToken: F.auditToken)]), "DNSBlockRequest")
        try expectWire(
            DNSBlockReply(answers: [DNSBlockAnswer(blocked: true, ruleID: "rule-1", groupID: "group-1"), .allowed], blockingEnabled: true),
            "DNSBlockReply")
        // The alias pair came later: both keys are left out without one, so the goldens above stay as they were.
        let behind = DNSBlockQuery(name: "shop.example", queryType: 1, appAuditToken: F.auditToken, aliases: ["shop.tracker.example"])
        try expectWire(DNSBlockRequest(queries: [behind]), "DNSBlockRequestAliases")
        let named = DNSBlockAnswer(blocked: true, ruleID: "rule-1", groupID: "group-1", alias: "shop.tracker.example")
        try expectWire(DNSBlockReply(answers: [named], blockingEnabled: true), "DNSBlockReplyAlias")
        #expect(DNSBlockRequest.maximumQueries == 64)
        #expect(DNSLogBatch.maximumEntries == 256)
        // An outcome this build does not know decodes as `dropped` instead of failing the whole batch.
        let unknown = try WireCoding.decoder.decode([DNSLogOutcome].self, from: Data(#"["answered","sinkholed"]"#.utf8))
        #expect(unknown == [.answered, .dropped])
    }

    /// Pins invariants.md X37 (owner decision 1): `filterAvailability` carries the filter's counts one way and the fail mode the other.
    /// A report without the newer counts' keys, and a mode this build does not know, still decode.
    @Test("the filter availability report and reply match their goldens, and newer values still decode")
    func filterAvailability() throws {
        let report = try expectWire(FilterAvailabilityReport(withoutDecision: 12, overloaded: 7, denied: 3), "FilterAvailabilityReport")
        #expect(report.contains(#""version":\#(WireVersion.provider)"#), "\(report)")
        try expectWire(FilterAvailabilityReply(failMode: .denyOnOverload), "FilterAvailabilityReply")
        let future = try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: Data(#"{"failMode":"askTheUser"}"#.utf8))
        #expect(future.failMode == .unknown("askTheUser"))
    }

    /// `flowsToEnd` names the running connections by the identifiers of their envelopes.
    @Test("the flows to end reply matches its golden")
    func flowsToEnd() throws { try expectWire(FlowsToEndReply(flowIDs: [F.flowUUID]), "FlowsToEndReply") }
}
