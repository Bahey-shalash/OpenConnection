import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats
import TrafficStatsTestSupport

/// Golden `traffic.snapshot` and `traffic.log` written by the current code with the fixed test key.
struct PersistentTrafficHistoryGoldenTests {
    let scratch = ScratchFolder("traffic-golden")
    private let key = TrafficStoreFixture.key

    init() async throws { try await GoldenRecording.shared.recordOnce() }
    private func aad(_ magic: String, _ seq: UInt64) -> Data {
        var d = Data(magic.utf8)
        for i in 0..<8 { d.append(UInt8((seq >> UInt64(8 * i)) & 0xff)) }
        return d
    }

    private func open(_ sealed: Data, magic: String, seq: UInt64) throws -> [UInt8] {
        let box = try AES.GCM.SealedBox(combined: sealed)
        return [UInt8](try AES.GCM.open(box, using: key, authenticating: aad(magic, seq)))
    }

    /// Pins invariants.md D36: the committed store opens, replays its journal and reports no damage.
    @Test("committed store opens and replays its journal")
    func committedStoreOpensAndReplaysItsJournal() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore(at: scratch.storeDirectory())
        let store = try PersistentTrafficHistory(directory: dir, key: key, durable: false, clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        #expect(recovery.replayedRecords == 2)
        #expect(recovery.skippedStaleRecords == 0)
        #expect(recovery.discardedTailBytes == 0)
        #expect(!recovery.createdFresh)
        #expect(!recovery.generationCounterInitialized)
        let generation = await store.generation
        #expect(generation == 4)
        let history = await store.history
        #expect(history.users == [0, 7])
        let all = history.counters(.all)
        #expect(all.bytesIn == 30)
        #expect(all.bytesOut == 5)
        #expect(all.connections == 2)
        #expect(history.counters(.process, name: "team.app.B").bytesIn == 20)
    }

    /// Pins invariants.md D36: snapshot file layout (magic, u64 little-endian sequence, one combined AES-GCM box with magic+sequence as AAD).
    @Test("snapshot file layout")
    func snapshotFileLayout() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.snapshot")
        #expect(Array(data.prefix(8)) == Array("OCTSNP01".utf8))
        #expect(Array(data[8..<16]) == [2, 0, 0, 0, 0, 0, 0, 0], "snapshot sequence is the compaction's generation")
        let plain = try open(data.dropFirst(16), magic: "OCTSNP01", seq: 2)
        #expect(plain.first == 2, "multi-user container version byte (D37)")
        #expect(throws: (any Error).self, "the sequence is authenticated") { try open(data.dropFirst(16), magic: "OCTSNP01", seq: 3) }
        #expect(throws: (any Error).self, "the magic is authenticated") { try open(data.dropFirst(16), magic: "OCTLOG01", seq: 2) }
    }

    /// Pins invariants.md D36 and D37: journal framing (u32 length, u64 sequence, sealed batch) and the batch's operations.
    @Test("journal framing and operations")
    func journalFramingAndOperations() throws {
        let data = [UInt8](try GoldenFile.read(TrafficStoreFixture.topic, "traffic.log"))
        #expect(Array(data.prefix(8)) == Array("OCTLOG01".utf8))
        var pos = 8
        var records: [(seq: UInt64, plain: [UInt8])] = []
        while pos < data.count {
            #expect(pos + 12 <= data.count)
            let length = Int(data[pos]) | Int(data[pos + 1]) << 8 | Int(data[pos + 2]) << 16 | Int(data[pos + 3]) << 24
            var seq: UInt64 = 0
            for i in 0..<8 { seq |= UInt64(data[pos + 4 + i]) << UInt64(8 * i) }
            let sealed = Data(data[(pos + 12)..<(pos + 12 + length)])
            records.append((seq, try open(sealed, magic: "OCTLOG01", seq: seq)))
            pos += 12 + length
        }
        #expect(pos == data.count)
        #expect(records.map(\.seq) == [3, 4], "records continue after the snapshot's sequence")
        for (record, expected) in zip(records, [TrafficStoreFixture.record3, TrafficStoreFixture.record4]) {
            var reader = ByteReader(record.plain)
            let count = try reader.count()
            #expect(count == expected.count)
            var decoded: [HistoryOperation] = []
            for _ in 0..<count { decoded.append(try HistoryOperation.decode(from: &reader)) }
            #expect(reader.atEnd)
            #expect(decoded == expected)
            var writer = ByteWriter()
            writer.uv(UInt64(expected.count))
            for op in expected { op.encode(into: &writer) }
            #expect(record.plain == writer.bytes, "re-encoding the operations gives the committed plaintext")
        }
        // Tags in the first record: 65 (open with helper and user), 33 + 2 (data with user); the second: 2 (rule match without user).
        #expect(records[0].plain[1] == 65)
        #expect(records[1].plain[1] == 2)
    }

    /// Pins invariants.md D36: recovery stops at the first torn record and truncates it, keeping the earlier one.
    @Test("torn tail of committed journal is truncated")
    func tornTailOfCommittedJournalIsTruncated() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore(at: scratch.storeDirectory())
        let logURL = dir.appendingPathComponent("traffic.log")
        let full = try Data(contentsOf: logURL)
        try full.dropLast(5).write(to: logURL)
        let counter = InMemoryGenerationCounter(3)
        let store = try PersistentTrafficHistory(
            directory: dir, key: key, durable: false, generationProtection: .custom(counter), clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        #expect(recovery.replayedRecords == 1)
        #expect(recovery.discardedTailBytes > 0)
        let size = try FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? Int
        #expect(size == full.count - 5 - recovery.discardedTailBytes)
        let generation = await store.generation
        #expect(generation == 3)
    }
}
