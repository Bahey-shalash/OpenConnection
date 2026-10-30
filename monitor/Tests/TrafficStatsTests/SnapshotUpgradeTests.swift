import XCTest

@testable import TrafficStats

/// Old stores open under the seven tiers (history-store-design.md, section 4): the committed version 1 and 3 goldens are read
/// fixtures now. Their four tiers load into tiers 1 to 4, tiers 5 to 7 start empty, the first compaction writes version 4, and
/// any other tier list is still refused.
final class SnapshotUpgradeTests: XCTestCase {
    private let topic = TrafficStoreFixture.topic

    func testCommittedPayloadLoadsIntoTheFirstFourOfSevenTiers() throws {
        let committed = [UInt8](try GoldenFile.read(topic, "snapshot-payload.bin"))
        let old = try TrafficHistory.decodeSnapshot(committed, configuration: HistoryConfiguration())
        let new = try TrafficHistory.decodeSnapshot(committed, configuration: .allTime)
        XCTAssertEqual(new.users, [0, 7])
        XCTAssertEqual(new.bucketCountsPerTier, old.bucketCountsPerTier + [0, 0, 0])
        for kind in CounterKind.allCases {
            XCTAssertEqual(new.top(kind, windowSeconds: nil, limit: 100), old.top(kind, windowSeconds: nil, limit: 100), "\(kind)")
            XCTAssertEqual(new.counters(kind, windowSeconds: 3_600), old.counters(kind, windowSeconds: 3_600), "\(kind)")
        }
        XCTAssertEqual(new.connections(), old.connections())
        XCTAssertEqual(new.allRuleUsage(), old.allRuleUsage())
        // Written again, it is version 4 inside the same container.
        let rewritten = new.encodeSnapshot()
        XCTAssertEqual(rewritten.first, 2)
        XCTAssertEqual(new.partitions[0]?.encodeSnapshot().first, 4)
        XCTAssertEqual(try TrafficHistory.decodeSnapshot(rewritten, configuration: .allTime).encodeSnapshot(), rewritten)
    }

    func testOnlyTheFourTiersOfThreeDaysAreUpgraded() throws {
        let committed = [UInt8](try GoldenFile.read(topic, "snapshot-payload.bin"))
        var longer = HistoryConfiguration.allTime
        longer.tiers[3].retentionSeconds = 518_400
        var otherAdded = HistoryConfiguration()
        otherAdded.tiers.insert(TierSpec(bucketSeconds: 5, retentionSeconds: 600), at: 1)
        otherAdded.tiers[2].retentionSeconds = 3_600
        for configuration in [longer, otherAdded] {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(committed, configuration: configuration)) {
                XCTAssertEqual($0 as? TrafficStatsError, .configurationMismatch)
            }
        }
        // A version 1 snapshot of other tiers loads only under exactly those tiers, as before.
        var custom = HistoryConfiguration()
        custom.tiers = [TierSpec(bucketSeconds: 1, retentionSeconds: 60), TierSpec(bucketSeconds: 60, retentionSeconds: 3_600)]
        var p = try UserTrafficHistory(configuration: custom, salt: Array(repeating: 4, count: 16))
        p.apply(.event(.open(at: 100, connectionID: "c", codeIdentity: "/a", outcome: .allowed)))
        let bytes = p.encodeSnapshot()
        XCTAssertEqual(bytes.first, 1)
        XCTAssertNoThrow(try UserTrafficHistory.decodeSnapshot(bytes, configuration: custom))
        custom.tiers.append(TierSpec(bucketSeconds: 3_600, retentionSeconds: 86_400))
        XCTAssertThrowsError(try UserTrafficHistory.decodeSnapshot(bytes, configuration: custom)) {
            XCTAssertEqual($0 as? TrafficStatsError, .configurationMismatch)
        }
    }

    func testCommittedStoreOpensUnderSevenTiersAndItsFirstCompactionWritesVersion4() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: .allTime, durable: false, clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        XCTAssertEqual(recovery.replayedRecords, 2)
        let history = await store.history
        XCTAssertEqual(history.counters(.all).bytesIn, 30)
        XCTAssertEqual(history.counters(.process, name: "team.app.B").bytesIn, 20)
        try await store.compact()
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: .allTime, durable: false, clock: TrafficStoreFixture.clock)
        let back = await reopened.history
        XCTAssertEqual(back.partitions.values.map { $0.encodeSnapshot().first }, [4, 4])
        XCTAssertEqual(back.encodeSnapshot(), history.encodeSnapshot())
        // An older build, which knows only the four tiers, refuses the version 4 store and changes nothing.
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted().map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        XCTAssertThrowsError(
            try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock))
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted().map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        XCTAssertEqual(before, after)
    }

    /// BUG-MON-05 across a restart: the overflow share is in the version 4 snapshot, so a hide after a restore still takes it from
    /// "(other)" and not from the key added later.
    func testHideAfterARestoreTakesTheOverflowShareFromOther() throws {
        var configuration = HistoryConfiguration()
        configuration.maxKeysPerBucket = 4
        let t0: Int64 = 1_800_000_000
        var history = try TrafficHistory(configuration: configuration)
        func apply(_ id: String, _ process: String, _ bytes: UInt64) {
            XCTAssertNil(history.apply(.event(.open(at: t0, connectionID: id, codeIdentity: process, outcome: .allowed))))
            XCTAssertNil(history.apply(.event(.data(at: t0, connectionID: id, bytesIn: bytes, bytesOut: 0))))
        }
        func other() -> UInt64 { history.top(.process, windowSeconds: 60, limit: 20).first { $0.name == "(other)" }?.counters.bytesIn ?? 0 }
        for (i, name) in ["x1", "x2", "x3"].enumerated() { apply("c-\(name)", "/\(name)", UInt64(1 + i)) }
        apply("c-a", "/a", 1000)
        XCTAssertEqual(history.hide(connectionIDs: ["c-x1", "c-x2", "c-x3"]), 3)
        apply("c-a2", "/a", 5)
        XCTAssertEqual(other(), 1000)
        // The restart.
        let bytes = history.encodeSnapshot()
        XCTAssertEqual(history.partitions[0]?.encodeSnapshot().first, 4)
        history = try TrafficHistory.decodeSnapshot(bytes, configuration: configuration)
        XCTAssertEqual(history.hide(connectionIDs: ["c-a"]), 1)
        XCTAssertEqual(history.counters(.process, name: "/a", windowSeconds: 60).bytesIn, 5)
        XCTAssertEqual(other(), 0)
        XCTAssertEqual(history.counters(.hidden, windowSeconds: 60).bytesIn, 1000 + 1 + 2 + 3)
    }
}
