import XCTest
import Foundation
import ConnectionHistory
import PolicyCore
@testable import PolicyService

/// Golden payloads of the provider role (`ProviderRPC`). `evaluate`, `poll`, `report` and `observeDNS` use a plain `JSONEncoder` and
/// `JSONDecoder` (dates as seconds since 1 January 2001); the calls added later use the `ConfigurationWire` coders (ISO 8601).
final class ProviderRPCGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "ProviderRPC"
    /// The provider's coder with sorted keys, so the golden bytes are stable. Key order is not part of the contract; the date strategy is.
    private var plainEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    @discardableResult
    private func assertPlain<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(value, topic, name + ".json", encoder: plainEncoder, decoder: JSONDecoder(), file: file, line: line)
    }
    @discardableResult
    private func assertWire<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(
            value, topic, name + ".json", encoder: ConfigurationWire.encoder, decoder: ConfigurationWire.decoder, file: file, line: line)
    }

    private var envelope: ProviderFlowEnvelope {
        ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, sourceProcessAuditToken: F.otherAuditToken, direction: .outgoing, transport: .udp,
            remoteAddress: "2001:db8::1", remotePort: 53, assertedHostname: "example.com", observedAt: F.date)
    }

    /// Pins invariants.md X11, X33 and D52: the flow envelope is plain JSON, `observedAt` is seconds since 2001, tokens are base64.
    func testFlowEnvelopeUsesThePlainCoder() throws {
        let text = try assertPlain(envelope, "ProviderFlowEnvelope")
        XCTAssertTrue(text.contains(#""observedAt":\#(F.referenceSeconds)"#), text)
        XCTAssertTrue(text.contains(#""sourceAppAuditToken":"\#(F.auditToken.base64EncodedString())""#))
        XCTAssertTrue(text.contains(#""id":"00000000-0000-4000-8000-0000000000F1""#), "flow IDs travel as upper-case UUID strings")
        // The same bytes through the ISO decoder fail: the two coders are not interchangeable.
        XCTAssertThrowsError(try ConfigurationWire.decoder.decode(ProviderFlowEnvelope.self, from: Data(text.utf8)))
        // An ICMP flow carries no port: the key is left out.
        let icmp = ProviderFlowEnvelope(
            id: F.flowUUID, sourceAppAuditToken: F.auditToken, direction: .incoming, transport: .icmp, remoteAddress: "192.0.2.1", observedAt: F.date)
        XCTAssertFalse(try assertPlain(icmp, "ProviderFlowEnvelopeICMP").contains("remotePort"))
    }

    /// Pins invariants.md X33: an unknown direction or transport makes the envelope undecodable ("Malformed provider request").
    func testUnknownDirectionOrTransportIsNotAnEnvelope() throws {
        let committed = String(decoding: try plainEncoder.encode(envelope), as: UTF8.self)
        for (from, to) in [(#""direction":"outgoing""#, #""direction":"sideways""#), (#""transport":"udp""#, #""transport":"sctp""#)] {
            let damaged = committed.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(damaged, committed)
            XCTAssertThrowsError(try JSONDecoder().decode(ProviderFlowEnvelope.self, from: Data(damaged.utf8)), to)
        }
    }

    /// Pins invariants.md X11 (evaluate and poll replies, plain coder).
    func testEvaluationReplies() throws {
        try assertPlain(ProviderEvaluation(state: .pending, decision: nil), "ProviderEvaluationPending")
        try assertPlain(ProviderEvaluation(state: .decided, decision: F.decision), "ProviderEvaluationDecided")
    }

    /// Pins invariants.md X11 and X35 (the report payload: cumulative counters and a plain-coder date).
    func testReport() throws {
        let report = ProviderReport(
            flowID: F.flowUUID, disposition: .allow, observation: TrafficObservation(sequence: 2, observedAt: F.date, sent: 100, received: 200, closed: true))
        let text = try assertPlain(report, "ProviderReport")
        XCTAssertTrue(text.contains(#""observedAt":\#(F.referenceSeconds)"#), text)
    }

    /// Pins invariants.md X11 (the DNS observation of `observeDNS`, plain coder).
    func testDNSObservation() throws {
        let observation = DNSObservationEnvelope(
            appAuditToken: F.auditToken, query: Data([0x12, 0x34, 0x01, 0x00]), response: Data([0x12, 0x34, 0x81, 0x80]), resolverHost: "dns.example",
            resolverAddress: "192.0.2.53", resolverPort: 853, resolverTransport: "tls")
        try assertPlain(observation, "DNSObservationEnvelope")
    }

    /// Pins invariants.md X11 and X41: the calls added later use the ISO 8601 coders.
    func testLaterProviderCallsUseConfigurationWire() throws {
        let profile = try assertWire(ActiveDNSProfileReply(profileID: "work", changedAt: F.date), "ActiveDNSProfileReply")
        XCTAssertTrue(profile.contains(#""changedAt":"\#(F.isoDate)""#))
        try assertWire(F.metricsReport, "DNSMetricsReport")
        let record = DNSLogRecord(
            time: F.date, appAuditToken: F.auditToken, name: "tracker.example", queryType: "AAAA", outcome: .blocked, resolverRole: .none, channel: "tcp",
            route: "profile", responseCode: 0, answerSummary: "::", latencyMilliseconds: 0.5, ruleID: "rule-1", groupID: "group-1")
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
        let unknown = try ConfigurationWire.decoder.decode([DNSLogOutcome].self, from: Data(#"["answered","sinkholed"]"#.utf8))
        XCTAssertEqual(unknown, [.answered, .dropped])
    }
}
