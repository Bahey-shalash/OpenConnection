import XCTest
import Foundation
import ConnectionHistory
import PolicyCore
import PolicyWireTestSupport
import PolicyWire

/// Golden payloads of the first four agent RPCs (`history`, `hide`, `prompts`, `respond`). Since wave 3 they use `WireCoding` like every
/// other call (CC-SVC-06): dates are ISO 8601, the same as a `Prompt` inside `IdentityChangeResult` (`ConfigurationWireGoldenTests`).
final class AgentLegacyRPCGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "AgentLegacyRPC"

    @discardableResult
    private func assertWire<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, file: file, line: line)
    }

    /// Pins invariants.md X11 and D52: `prompts` replies with `[Prompt]` in `WireCoding`; the flow time is ISO 8601.
    func testPromptsReply() throws {
        let text = try assertWire([F.prompt], "PromptList")
        XCTAssertTrue(text.contains(#""timestamp":"\#(F.isoDate)""#), text)
        XCTAssertTrue(text.contains(#""storedAt":"\#(F.isoDate)""#), "nested dates follow the same strategy")
        XCTAssertThrowsError(try JSONDecoder().decode([Prompt].self, from: Data(text.utf8)), "a plain decoder cannot read it")
    }

    /// Pins invariants.md X11 and X13: `respond` replies with a `ServiceDecision`.
    func testRespondReply() throws {
        try assertWire(F.decision, "ServiceDecision")
    }

    /// Pins invariants.md X11: `history` replies with the caller's `UserHistorySnapshot` in `WireCoding`.
    func testHistoryReply() async throws {
        let store = try ConnectionHistoryStore()
        let descriptor = ConnectionDescriptor(
            flowID: F.flowUUID.uuidString, userID: 501, processInstanceID: "audit-token:AAEC", executablePath: "/usr/bin/curl", remoteAddress: "203.0.113.9",
            remotePort: 443, verifiedHostnames: ["example.com"], startedAt: F.date, historicalVerdict: .allowed, historicalRuleID: "rule-1")
        try await store.open(descriptor, now: F.date)
        try await store.observe(
            flowID: F.flowUUID.uuidString, userID: 501, TrafficObservation(sequence: 1, observedAt: F.date, sent: 100, received: 200), now: F.date)
        let snapshot = try await store.snapshot(viewerUID: 501, now: F.date)
        let text = try assertWire(snapshot, "UserHistorySnapshot")
        let committed = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: Data(text.utf8))
        XCTAssertEqual(committed, snapshot)
    }
}
