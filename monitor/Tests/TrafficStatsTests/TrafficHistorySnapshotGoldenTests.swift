import XCTest

@testable import TrafficStats

/// Golden snapshot payload (the plaintext inside `traffic.snapshot`) of a fixed history with a fixed salt.
final class TrafficHistorySnapshotGoldenTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000
    private let topic = "TrafficStore"
    private let fileName = "snapshot-payload.bin"

    private func fixedHistory() throws -> TrafficHistory {
        var history = try TrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 7, count: 16))
        let events: [TrafficEvent] =
            [
                .open(
                    at: t0, connectionID: "c1", codeIdentity: "team.app.A", host: "a.example.com", remoteAddress: "203.0.113.5", remotePort: 443,
                    ruleID: "r1", outcome: .allowed),
                .data(at: t0 + 1, connectionID: "c1", bytesIn: 10, bytesOut: 5),
                .open(
                    at: t0 + 2, connectionID: "c2", codeIdentity: "team.app.B", host: "b.example.com", remoteAddress: "198.51.100.7", remotePort: 8443,
                    outcome: .denied, userID: 7, via: "/usr/bin/helper"),
                .data(at: t0 + 3, connectionID: "c2", bytesIn: 20, bytesOut: 0, userID: 7)
            ]
        for event in events { XCTAssertNil(history.apply(.event(event))) }
        history.apply(.ruleMatch(ruleID: "r1", at: t0 + 5))
        return history
    }

    /// Pins invariants.md D37: the multi-user container (version byte 2, per-user versions 1 and 3) encodes the fixed history to the committed bytes.
    func testEncodingMatchesTheCommittedPayload() throws {
        let encoded = Data(try fixedHistory().encodeSnapshot())
        try GoldenFile.record(encoded, topic, fileName)
        XCTAssertEqual(encoded, try GoldenFile.read(topic, fileName))
        XCTAssertEqual(encoded.first, 2)
    }

    /// Pins invariants.md D37 and D38: the committed payload decodes with the default tiers (1/300, 10/3600, 60/86400, 600/259200).
    func testCommittedPayloadDecodesWithTheDefaultTiers() throws {
        let configuration = HistoryConfiguration()
        XCTAssertEqual(configuration.tiers.map { [$0.bucketSeconds, $0.retentionSeconds] }, [[1, 300], [10, 3600], [60, 86_400], [600, 259_200]])
        let history = try TrafficHistory.decodeSnapshot([UInt8](try GoldenFile.read(topic, fileName)), configuration: configuration)
        XCTAssertEqual(history.users, [0, 7])
        XCTAssertEqual(history.counters(.all).bytesIn, 30)
        XCTAssertEqual(history.counters(.all).connections, 2)
        XCTAssertEqual(history.encodeSnapshot(), [UInt8](try GoldenFile.read(topic, fileName)), "decode then encode is the identity")
    }

    /// Pins invariants.md D38: a snapshot whose tiers differ from the configuration is refused.
    func testCommittedPayloadIsRefusedUnderDifferentTiers() throws {
        var other = HistoryConfiguration()
        other.tiers[3].retentionSeconds = 518_400
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot([UInt8](try GoldenFile.read(topic, fileName)), configuration: other)) {
            XCTAssertEqual($0 as? TrafficStatsError, .configurationMismatch)
        }
    }
}
