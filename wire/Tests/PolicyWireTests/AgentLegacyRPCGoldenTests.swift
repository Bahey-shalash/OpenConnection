import Testing
import Foundation
import PolicyCore
import PolicyWireTestSupport
import SharedTestSupport
import PolicyWire

/// Golden payloads of the first four agent RPCs (`history`, `hide`, `prompts`, `respond`). Since wave 3 they use `WireCoding` like every
/// other call (CC-SVC-06): dates are ISO 8601, the same as a `Prompt` inside `IdentityChangeResult` (`ConfigurationWireGoldenTests`).
struct AgentLegacyRPCGoldenTests {
    private typealias F = WireGoldenFixtures
    private let topic = "AgentLegacyRPC"

    @discardableResult
    private func expectWire<T: Codable>(_ value: T, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> String
    {
        try GoldenFile.expectCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md X11 and D52: `prompts` replies with `[Prompt]` in `WireCoding`; the flow time is ISO 8601.
    @Test("the prompts reply matches its golden, with ISO 8601 dates")
    func promptsReply() throws {
        let text = try expectWire([F.prompt], "PromptList")
        #expect(text.contains(#""timestamp":"\#(F.isoDate)""#), "\(text)")
        #expect(text.contains(#""storedAt":"\#(F.isoDate)""#), "nested dates follow the same strategy")
        #expect(throws: (any Error).self, "a plain decoder cannot read it") { try JSONDecoder().decode([Prompt].self, from: Data(text.utf8)) }
    }

    /// Pins invariants.md X11 and X13: `respond` replies with a `ServiceDecision`.
    @Test("the respond reply matches its golden")
    func respondReply() throws {
        try expectWire(F.decision, "ServiceDecision")
    }

    /// Pins invariants.md X11: `history` replies with the caller's `UserHistorySnapshot` in `WireCoding`.
    @Test("the history reply matches its golden")
    func historyReply() async throws {
        // The reply of a history store that saw one flow and one report at `F.date`: three tiers, one bucket each, for the flow and the user.
        let descriptor = ConnectionDescriptor(
            flowID: F.flowUUID.uuidString, userID: 501, processInstanceID: "audit-token:AAEC", executablePath: "/usr/bin/curl", remoteAddress: "203.0.113.9",
            remotePort: 443, verifiedHostnames: ["example.com"], startedAt: F.date, historicalVerdict: .allowed, historicalRuleID: "rule-1")
        let traffic = TrafficCounter(sent: 100, received: 200)
        let timeline = ["day", "hour", "recent"].map { TimelineBucket(tierID: $0, start: F.date, traffic: traffic) }
        let snapshot = UserHistorySnapshot(
            userID: 501, totalTraffic: traffic, hiddenTraffic: TrafficCounter(), connectionsOpened: 1, hiddenConnections: 0,
            connections: [
                ConnectionRecord(
                    descriptor: descriptor, latest: TrafficObservation(sequence: 1, observedAt: F.date, sent: 100, received: 200), timeline: timeline)
            ], timeline: timeline, hiddenTimeline: [])
        let text = try expectWire(snapshot, "UserHistorySnapshot")
        let committed = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: Data(text.utf8))
        #expect(committed == snapshot)
    }
}
