import XCTest
import Foundation
import ConnectionHistory
import PolicyCore
import PolicyWireTestSupport
import PolicyWire

/// Golden payloads of the provider role (`ProviderRPC`). Every call uses `WireCoding` (ISO 8601 dates); before wave 3 `evaluate`, `poll`,
/// `report` and `observeDNS` used a plain `JSONEncoder` with dates as seconds since 1 January 2001 (CC-SVC-06).
final class ProviderRPCGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "ProviderRPC"

    @discardableResult
    private func assertWire<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, file: file, line: line)
    }

    private var envelope: ProviderFlowEnvelope {
        ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, sourceProcessAuditToken: F.otherAuditToken, direction: .outgoing, transport: .udp,
            remoteAddress: "2001:db8::1", remotePort: 53, assertedHostname: "example.com", observedAt: F.date)
    }

    /// Pins invariants.md X11, X33 and D52: the flow envelope uses `WireCoding`, `observedAt` is ISO 8601, tokens are base64.
    func testFlowEnvelopeUsesTheWireCoder() throws {
        let text = try assertWire(envelope, "ProviderFlowEnvelope")
        XCTAssertTrue(text.contains(#""observedAt":"\#(F.isoDate)""#), text)
        XCTAssertTrue(text.contains(#""version":\#(WireVersion.provider)"#), text)
        XCTAssertTrue(text.contains(#""sourceAppAuditToken":"\#(F.auditToken.base64EncodedString())""#))
        XCTAssertTrue(text.contains(#""id":"00000000-0000-4000-8000-0000000000F1""#), "flow IDs travel as upper-case UUID strings")
        // A plain decoder cannot read these bytes, so a client on the old coder fails instead of shifting the date.
        XCTAssertThrowsError(try JSONDecoder().decode(ProviderFlowEnvelope.self, from: Data(text.utf8)))
        // An ICMP flow carries no port: the key is left out.
        let icmp = ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, direction: .incoming, transport: .icmp, remoteAddress: "192.0.2.1", observedAt: F.date)
        XCTAssertFalse(try assertWire(icmp, "ProviderFlowEnvelopeICMP").contains("remotePort"))
    }

    /// Pins invariants.md X33: an unknown direction or transport makes the envelope undecodable ("Malformed provider request").
    func testUnknownDirectionOrTransportIsNotAnEnvelope() throws {
        let committed = String(decoding: try WireCoding.encoder.encode(envelope), as: UTF8.self)
        for (from, to) in [(#""direction":"outgoing""#, #""direction":"sideways""#), (#""transport":"udp""#, #""transport":"sctp""#)] {
            let damaged = committed.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(damaged, committed)
            XCTAssertThrowsError(try WireCoding.decoder.decode(ProviderFlowEnvelope.self, from: Data(damaged.utf8)), to)
        }
    }

    /// Pins invariants.md X11 (evaluate and poll replies).
    func testEvaluationReplies() throws {
        try assertWire(ProviderEvaluation(state: .pending, decision: nil), "ProviderEvaluationPending")
        try assertWire(ProviderEvaluation(state: .decided, decision: F.decision), "ProviderEvaluationDecided")
    }

    /// Pins invariants.md X11 and X35 (the report payload: cumulative counters and an ISO 8601 date).
    func testReport() throws {
        let report = ProviderReport(
            flowID: F.flowUUID, disposition: .allow, observation: TrafficObservation(sequence: 2, observedAt: F.date, sent: 100, received: 200, closed: true))
        let text = try assertWire(report, "ProviderReport")
        XCTAssertTrue(text.contains(#""observedAt":"\#(F.isoDate)""#), text)
    }

    /// Pins invariants.md X11 (the DNS observation of `observeDNS`).
    func testDNSObservation() throws {
        let observation = DNSObservationEnvelope(
            appAuditToken: F.auditToken, query: Data([0x12, 0x34, 0x01, 0x00]), response: Data([0x12, 0x34, 0x81, 0x80]), resolverHost: "dns.example",
            resolverAddress: "192.0.2.53", resolverPort: 853, resolverTransport: .tls)
        try assertWire(observation, "DNSObservationEnvelope")
    }

    /// Pins invariants.md X11 and X41: the calls added later, also in `WireCoding`.
    func testLaterProviderCalls() throws {
        let profile = try assertWire(ActiveDNSProfileReply(profileID: "work", changedAt: F.date), "ActiveDNSProfileReply")
        XCTAssertTrue(profile.contains(#""changedAt":"\#(F.isoDate)""#))
        try assertWire(F.metricsReport, "DNSMetricsReport")
        let record = DNSLogRecord(
            time: F.date, appAuditToken: F.auditToken, name: "tracker.example", queryType: "AAAA", outcome: .blocked, resolverRole: .none, channel: .tcp,
            route: .profile, responseCode: 0, answerSummary: "::", latencyMilliseconds: 0.5, ruleID: "rule-1", groupID: "group-1")
        try assertWire(DNSLogBatch(entries: [record]), "DNSLogBatch")
        try assertWire(DNSTelemetryAck(loggingActive: true, accepted: 1), "DNSTelemetryAck")
        try assertWire(
            DNSBlockRequest(queries: [DNSBlockQuery(name: "tracker.example", queryType: 1, appAuditToken: F.auditToken)]), "DNSBlockRequest")
        try assertWire(
            DNSBlockReply(answers: [DNSBlockAnswer(blocked: true, ruleID: "rule-1", groupID: "group-1"), .allowed], blockingEnabled: true),
            "DNSBlockReply")
        XCTAssertEqual(DNSBlockRequest.maximumQueries, 64)
        XCTAssertEqual(DNSLogBatch.maximumEntries, 256)
        // An outcome this build does not know decodes as `dropped` instead of failing the whole batch.
        let unknown = try WireCoding.decoder.decode([DNSLogOutcome].self, from: Data(#"["answered","sinkholed"]"#.utf8))
        XCTAssertEqual(unknown, [.answered, .dropped])
    }

    /// Pins invariants.md X37 (owner decision 1): `filterAvailability` carries the filter's counts one way and the fail mode the other.
    /// A report without the newer counts' keys, and a mode this build does not know, still decode.
    func testFilterAvailability() throws {
        let report = try assertWire(FilterAvailabilityReport(withoutDecision: 12, overloaded: 7, denied: 3), "FilterAvailabilityReport")
        XCTAssertTrue(report.contains(#""version":\#(WireVersion.provider)"#), report)
        try assertWire(FilterAvailabilityReply(failMode: .denyOnOverload), "FilterAvailabilityReply")
        let future = try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: Data(#"{"failMode":"askTheUser"}"#.utf8))
        XCTAssertEqual(future.failMode, .unknown("askTheUser"))
    }
}
