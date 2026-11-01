import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Version 4 goldens: a store whose journal holds the open-with-detail and report-state tags.
extension PersistentTrafficHistoryGoldenTests {
    @Test("committed version 4 store opens and replays its journal")
    func committedVersion4StoreOpensAndReplaysItsJournal() async throws {
        let dir = try TrafficStoreV4Fixture.copyOfGoldenStore(at: scratch.storeDirectory())
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreV4Fixture.key, configuration: TrafficStoreV4Fixture.configuration, durable: false,
            clock: TrafficStoreV4Fixture.clock)
        let recovery = await store.recovery
        #expect(recovery.replayedRecords == 4)
        #expect(recovery.discardedTailBytes == 0)
        #expect(!recovery.generationCounterInitialized)
        let history = await store.history
        // The stored state is the fixed history's but for the store's own salt.
        let fixed = try TrafficStoreV4Fixture.fixedHistory()
        #expect(history.users == fixed.users)
        #expect(history.bucketCountsPerTier == fixed.bucketCountsPerTier)
        #expect(history.connections() == fixed.connections())
        for kind in CounterKind.allCases { #expect(history.top(kind, windowSeconds: nil, limit: 50) == fixed.top(kind, windowSeconds: nil, limit: 50)) }
        #expect(history.destinationCount == fixed.destinationCount)
    }

    @Test("the version 4 journal holds the detail and report tags")
    func version4JournalHoldsTheDetailAndReportTags() throws {
        let data = [UInt8](try GoldenFile.read(TrafficStoreV4Fixture.topic, "traffic.log"))
        #expect(Array(data.prefix(8)) == Array("OCTLOG01".utf8))
        var pos = 8
        var tags: [UInt8] = []
        var decoded: [[HistoryOperation]] = []
        while pos < data.count {
            let length = Int(data[pos]) | Int(data[pos + 1]) << 8 | Int(data[pos + 2]) << 16 | Int(data[pos + 3]) << 24
            var seq: UInt64 = 0
            for i in 0..<8 { seq |= UInt64(data[pos + 4 + i]) << UInt64(8 * i) }
            var aad = Data("OCTLOG01".utf8)
            for i in 0..<8 { aad.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
            let box = try AES.GCM.SealedBox(combined: Data(data[(pos + 12)..<(pos + 12 + length)]))
            let plain = [UInt8](try AES.GCM.open(box, using: TrafficStoreV4Fixture.key, authenticating: aad))
            var reader = ByteReader(plain)
            let count = try reader.count()
            tags.append(plain[1])
            decoded.append(try (0..<count).map { _ in try HistoryOperation.decode(from: &reader) })
            pos += 12 + length
        }
        #expect(tags == [81, 4, 97, 5], "open with detail and report state, for user 0 and with a user ID")
        #expect(decoded == [TrafficStoreV4Fixture.record3, TrafficStoreV4Fixture.record4, TrafficStoreV4Fixture.record5, TrafficStoreV4Fixture.record6])
    }
}
