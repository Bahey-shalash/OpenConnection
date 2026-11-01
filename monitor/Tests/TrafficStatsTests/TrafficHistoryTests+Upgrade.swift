import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Old snapshots open under the seven tiers (history-store-design.md, section 4): the committed version 1 and 3 goldens are read
/// fixtures now. Their four tiers load into tiers 1 to 4, tiers 5 to 7 start empty, and any other tier list is still refused.
extension TrafficHistoryTests {
    private var topic: String { TrafficStoreFixture.topic }

    @Test("committed payload loads into the first four of seven tiers")
    func committedPayloadLoadsIntoTheFirstFourOfSevenTiers() throws {
        let committed = [UInt8](try GoldenFile.read(topic, "snapshot-payload.bin"))
        let old = try TrafficHistory.decodeSnapshot(committed, configuration: HistoryConfiguration())
        let new = try TrafficHistory.decodeSnapshot(committed, configuration: .allTime)
        #expect(new.users == [0, 7])
        #expect(new.bucketCountsPerTier == old.bucketCountsPerTier + [0, 0, 0])
        for kind in CounterKind.allCases {
            #expect(new.top(kind, windowSeconds: nil, limit: 100) == old.top(kind, windowSeconds: nil, limit: 100), "\(kind)")
            #expect(new.counters(kind, windowSeconds: 3_600) == old.counters(kind, windowSeconds: 3_600), "\(kind)")
        }
        #expect(new.connections() == old.connections())
        #expect(new.allRuleUsage() == old.allRuleUsage())
        // Written again, it is version 4 inside the same container.
        let rewritten = new.encodeSnapshot()
        #expect(rewritten.first == 2)
        #expect(new.partitions[0]?.encodeSnapshot().first == 4)
        #expect(try TrafficHistory.decodeSnapshot(rewritten, configuration: .allTime).encodeSnapshot() == rewritten)
    }

    @Test("only the four tiers of three days are upgraded")
    func onlyTheFourTiersOfThreeDaysAreUpgraded() throws {
        let committed = [UInt8](try GoldenFile.read(topic, "snapshot-payload.bin"))
        var longer = HistoryConfiguration.allTime
        longer.tiers[3].retentionSeconds = 518_400
        var otherAdded = HistoryConfiguration()
        otherAdded.tiers.insert(TierSpec(bucketSeconds: 5, retentionSeconds: 600), at: 1)
        otherAdded.tiers[2].retentionSeconds = 3_600
        for configuration in [longer, otherAdded] {
            #expect(throws: TrafficStatsError.configurationMismatch) { try TrafficHistory.decodeSnapshot(committed, configuration: configuration) }
        }
        // A version 1 snapshot of other tiers loads only under exactly those tiers, as before.
        var custom = HistoryConfiguration()
        custom.tiers = [TierSpec(bucketSeconds: 1, retentionSeconds: 60), TierSpec(bucketSeconds: 60, retentionSeconds: 3_600)]
        var p = try UserTrafficHistory(configuration: custom, salt: Array(repeating: 4, count: 16))
        p.apply(.event(.open(at: 100, connectionID: "c", codeIdentity: "/a", outcome: .allowed)))
        let bytes = p.encodeSnapshot()
        #expect(bytes.first == 1)
        #expect(throws: Never.self) { try UserTrafficHistory.decodeSnapshot(bytes, configuration: custom) }
        custom.tiers.append(TierSpec(bucketSeconds: 3_600, retentionSeconds: 86_400))
        #expect(throws: TrafficStatsError.configurationMismatch) { try UserTrafficHistory.decodeSnapshot(bytes, configuration: custom) }
    }

    /// BUG-MON-05 across a restart: the overflow share is in the version 4 snapshot, so a hide after a restore still takes it from
    /// "(other)" and not from the key added later.
    @Test("hide after a restore takes the overflow share from other")
    func hideAfterARestoreTakesTheOverflowShareFromOther() throws {
        var configuration = HistoryConfiguration()
        configuration.maxKeysPerBucket = 4
        let t0: Int64 = 1_800_000_000
        var history = try TrafficHistory(configuration: configuration)
        func apply(_ id: String, _ process: String, _ bytes: UInt64) {
            #expect(history.apply(.event(.open(at: t0, connectionID: id, codeIdentity: process, outcome: .allowed))) == nil)
            #expect(history.apply(.event(.data(at: t0, connectionID: id, bytesIn: bytes, bytesOut: 0))) == nil)
        }
        func other() -> UInt64 { history.top(.process, windowSeconds: 60, limit: 20).first { $0.name == "(other)" }?.counters.bytesIn ?? 0 }
        for (i, name) in ["x1", "x2", "x3"].enumerated() { apply("c-\(name)", "/\(name)", UInt64(1 + i)) }
        apply("c-a", "/a", 1000)
        #expect(history.hide(connectionIDs: ["c-x1", "c-x2", "c-x3"]) == 3)
        apply("c-a2", "/a", 5)
        #expect(other() == 1000)
        // The restart.
        let bytes = history.encodeSnapshot()
        #expect(history.partitions[0]?.encodeSnapshot().first == 4)
        history = try TrafficHistory.decodeSnapshot(bytes, configuration: configuration)
        #expect(history.hide(connectionIDs: ["c-a"]) == 1)
        #expect(history.counters(.process, name: "/a", windowSeconds: 60).bytesIn == 5)
        #expect(other() == 0)
        #expect(history.counters(.hidden, windowSeconds: 60).bytesIn == 1000 + 1 + 2 + 3)
    }
}
