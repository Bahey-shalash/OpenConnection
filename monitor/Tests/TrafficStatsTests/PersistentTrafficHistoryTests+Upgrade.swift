import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Old stores open under the seven tiers: the committed store of tiers 1 to 4 is opened under all seven and its first compaction writes version 4.
extension PersistentTrafficHistoryTests {
    @Test("committed store opens under seven tiers and its first compaction writes version 4")
    func committedStoreOpensUnderSevenTiersAndItsFirstCompactionWritesVersion4() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore(at: scratch.storeDirectory())
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: .allTime, durable: false, clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        #expect(recovery.replayedRecords == 2)
        let history = await store.history
        #expect(history.counters(.all).bytesIn == 30)
        #expect(history.counters(.process, name: "team.app.B").bytesIn == 20)
        try await store.compact()
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: .allTime, durable: false, clock: TrafficStoreFixture.clock)
        let back = await reopened.history
        #expect(back.partitions.values.map { $0.encodeSnapshot().first } == [4, 4])
        #expect(back.encodeSnapshot() == history.encodeSnapshot())
        // An older build, which knows only the four tiers, refuses the version 4 store and changes nothing.
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted().map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        #expect(throws: (any Error).self) {
            try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock)
        }
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted().map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        #expect(before == after)
    }
}
