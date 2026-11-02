import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The committed payloads of `TrafficHistory`: the snapshot payload (the plaintext inside `traffic.snapshot`) of a fixed history with a
/// fixed salt, in the multi-user container and in version 4, and today's query answers. Record with `OPENCONNECTION_RECORD_GOLDEN=1`.
struct TrafficHistoryGoldenTests {
    private let topic = TrafficStoreFixture.topic
    private let fileName = "snapshot-payload.bin"

    init() async throws { try await GoldenRecording.shared.recordOnce() }

    /// Pins invariants.md D37: the multi-user container (version byte 2, per-user versions 1 and 3) encodes the fixed history to the committed bytes.
    @Test("the fixed history encodes to the committed payload")
    func fixedHistoryEncodesToTheCommittedPayload() throws {
        let encoded = Data(try TrafficStoreFixture.fixedHistory().encodeSnapshot())
        #expect(try encoded == GoldenFile.read(topic, fileName))
        #expect(encoded.first == 2)
    }

    /// Pins invariants.md D37 and D38: the committed payload decodes with the default tiers (1/300, 10/3600, 60/86400, 600/259200).
    @Test("committed payload decodes with the default tiers")
    func committedPayloadDecodesWithTheDefaultTiers() throws {
        let configuration = HistoryConfiguration()
        #expect(configuration.tiers.map { [$0.bucketSeconds, $0.retentionSeconds] } == [[1, 300], [10, 3600], [60, 86_400], [600, 259_200]])
        let history = try TrafficHistory.decodeSnapshot([UInt8](try GoldenFile.read(topic, fileName)), configuration: configuration)
        #expect(history.users == [0, 7])
        #expect(history.counters(.all).bytesIn == 30)
        #expect(history.counters(.all).connections == 2)
        #expect(history.encodeSnapshot() == [UInt8](try GoldenFile.read(topic, fileName)), "decode then encode is the identity")
    }

    /// Pins invariants.md D38: a snapshot whose tiers differ from the configuration is refused.
    @Test("committed payload is refused under different tiers")
    func committedPayloadIsRefusedUnderDifferentTiers() throws {
        var other = HistoryConfiguration()
        other.tiers[3].retentionSeconds = 518_400
        #expect(throws: TrafficStatsError.configurationMismatch) {
            try TrafficHistory.decodeSnapshot([UInt8](try GoldenFile.read(topic, fileName)), configuration: other)
        }
    }

    /// Pins the version 4 layout: every tier holds data, rows carry detail, report state and overflow shares, and both users have
    /// destinations.
    @Test("the fixed version 4 history encodes to the committed payload")
    func fixedVersion4HistoryEncodesToTheCommittedPayload() throws {
        let history = try TrafficStoreV4Fixture.fixedHistory()
        #expect(history.bucketCountsPerTier.allSatisfy { $0 > 0 }, "\(history.bucketCountsPerTier)")
        #expect(history.partitions.values.allSatisfy { $0.encodeSnapshot().first == 4 })
        #expect(history.partitions[0]!.connections.values.contains { !$0.overflowed.isEmpty })
        #expect(history.destinationCount == 8)
        let encoded = Data(history.encodeSnapshot())
        let committed = try GoldenFile.read(TrafficStoreV4Fixture.topic, "snapshot-payload.bin")
        #expect(encoded == committed)
        let back = try TrafficHistory.decodeSnapshot([UInt8](committed), configuration: TrafficStoreV4Fixture.configuration)
        #expect(back.encodeSnapshot() == [UInt8](committed), "decode then encode is the identity")
        let c3 = back.connections(scope: .user(0)).first { $0.connectionID == "c3" }
        #expect(c3?.detail == TrafficStoreV4Fixture.detail("audit-token:c3", at: TrafficStoreV4Fixture.t0 + 450 * TrafficStoreV4Fixture.day))
        #expect(c3?.report == ReportState(disposition: .denied, sequence: 2, reportedAt: TrafficStoreV4Fixture.t0 + 450 * TrafficStoreV4Fixture.day + 7))
        #expect(back.counters(.all).bytesIn == 304)
    }

    @Test("the answers within three days match the recording")
    func answersWithinThreeDaysMatchTheRecording() throws {
        let rendered = try TrafficQueryRangeFixture.answers(configuration: HistoryConfiguration())
        let committed = try GoldenFile.read(TrafficQueryRangeFixture.topic, TrafficQueryRangeFixture.fileName)
        #expect(rendered == String(decoding: committed, as: UTF8.self))
    }

    /// The seven tiers give today's answers for every window up to 3 days (the pinned `TrafficQueryRange` answers).
    @Test("seven tiers give today's answers within three days")
    func sevenTiersGiveTodaysAnswersWithinThreeDays() throws {
        let committed = String(decoding: try GoldenFile.read(TrafficQueryRangeFixture.topic, TrafficQueryRangeFixture.fileName), as: UTF8.self)
        #expect(try TrafficQueryRangeFixture.answers(configuration: .allTime) == committed)
    }
}
