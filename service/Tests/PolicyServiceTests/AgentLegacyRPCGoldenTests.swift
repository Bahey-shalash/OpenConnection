import XCTest
import Foundation
import ConnectionHistory
import PolicyCore
@testable import PolicyService

/// Golden payloads of the first four agent RPCs (`history`, `hide`, `prompts`, `respond`). They use a plain `JSONEncoder`: dates are
/// seconds since 1 January 2001. The same `Prompt` type travels as ISO 8601 inside `IdentityChangeResult` (`ConfigurationWireGoldenTests`).
final class AgentLegacyRPCGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "AgentLegacyRPC"
    private var plainEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    @discardableResult
    private func assertPlain<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(value, topic, name + ".json", encoder: plainEncoder, decoder: JSONDecoder(), file: file, line: line)
    }

    /// Pins invariants.md X11 and D52: `prompts` replies with `[Prompt]` in the plain coder; the flow time is seconds since 2001.
    func testPromptsReply() throws {
        let text = try assertPlain([F.prompt], "PromptList")
        XCTAssertTrue(text.contains(#""timestamp":\#(F.referenceSeconds)"#), text)
        XCTAssertTrue(text.contains(#""storedAt":\#(F.referenceSeconds)"#), "nested dates follow the same strategy")
        XCTAssertThrowsError(try ConfigurationWire.decoder.decode([Prompt].self, from: Data(text.utf8)), "the ISO decoder cannot read it")
    }

    /// Pins invariants.md X11 and X13: `respond` replies with a plain `ServiceDecision`.
    func testRespondReply() throws {
        try assertPlain(F.decision, "ServiceDecision")
    }

    /// Pins invariants.md X11: `history` replies with the caller's `UserHistorySnapshot` in the plain coder.
    func testHistoryReply() async throws {
        let store = try ConnectionHistoryStore()
        let descriptor = ConnectionDescriptor(
            flowID: F.flowUUID.uuidString, userID: 501, processInstanceID: "audit-token:AAEC", executablePath: "/usr/bin/curl", remoteAddress: "203.0.113.9",
            remotePort: 443, verifiedHostnames: ["example.com"], startedAt: F.date, historicalVerdict: .allowed, historicalRuleID: "rule-1")
        try await store.open(descriptor, now: F.date)
        try await store.observe(
            flowID: F.flowUUID.uuidString, userID: 501, TrafficObservation(sequence: 1, observedAt: F.date, sent: 100, received: 200), now: F.date)
        let snapshot = try await store.snapshot(viewerUID: 501, now: F.date)
        let text = try assertPlain(snapshot, "UserHistorySnapshot")
        let committed = try JSONDecoder().decode(UserHistorySnapshot.self, from: Data(text.utf8))
        XCTAssertEqual(committed, snapshot)
    }
}
