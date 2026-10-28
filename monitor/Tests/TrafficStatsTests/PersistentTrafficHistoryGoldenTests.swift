import CryptoKit
import XCTest

@testable import TrafficStats

/// Golden `traffic.snapshot` and `traffic.log` written by the current code with the fixed test key.
final class PersistentTrafficHistoryGoldenTests: XCTestCase {
    private let key = TrafficStoreFixture.key

    override func setUp() async throws {
        try await TrafficStoreFixture.recordIfRequested()
    }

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
    func testCommittedStoreOpensAndReplaysItsJournal() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PersistentTrafficHistory(directory: dir, key: key, durable: false, clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        XCTAssertEqual(recovery.replayedRecords, 2)
        XCTAssertEqual(recovery.skippedStaleRecords, 0)
        XCTAssertEqual(recovery.discardedTailBytes, 0)
        XCTAssertFalse(recovery.createdFresh)
        XCTAssertFalse(recovery.generationCounterInitialized)
        let generation = await store.generation
        XCTAssertEqual(generation, 4)
        let history = await store.history
        XCTAssertEqual(history.users, [0, 7])
        let all = history.counters(.all)
        XCTAssertEqual(all.bytesIn, 30)
        XCTAssertEqual(all.bytesOut, 5)
        XCTAssertEqual(all.connections, 2)
        XCTAssertEqual(history.counters(.process, name: "team.app.B").bytesIn, 20)
    }

    /// Pins invariants.md D36: snapshot file layout (magic, u64 little-endian sequence, one combined AES-GCM box with magic+sequence as AAD).
    func testSnapshotFileLayout() throws {
        let data = try GoldenFile.read(TrafficStoreFixture.topic, "traffic.snapshot")
        XCTAssertEqual(Array(data.prefix(8)), Array("OCTSNP01".utf8))
        XCTAssertEqual(Array(data[8..<16]), [2, 0, 0, 0, 0, 0, 0, 0], "snapshot sequence is the compaction's generation")
        let plain = try open(data.dropFirst(16), magic: "OCTSNP01", seq: 2)
        XCTAssertEqual(plain.first, 2, "multi-user container version byte (D37)")
        XCTAssertThrowsError(try open(data.dropFirst(16), magic: "OCTSNP01", seq: 3), "the sequence is authenticated")
        XCTAssertThrowsError(try open(data.dropFirst(16), magic: "OCTLOG01", seq: 2), "the magic is authenticated")
    }

    /// Pins invariants.md D36 and D37: journal framing (u32 length, u64 sequence, sealed batch) and the batch's operations.
    func testJournalFramingAndOperations() throws {
        let data = [UInt8](try GoldenFile.read(TrafficStoreFixture.topic, "traffic.log"))
        XCTAssertEqual(Array(data.prefix(8)), Array("OCTLOG01".utf8))
        var pos = 8
        var records: [(seq: UInt64, plain: [UInt8])] = []
        while pos < data.count {
            XCTAssertLessThanOrEqual(pos + 12, data.count)
            let length = Int(data[pos]) | Int(data[pos + 1]) << 8 | Int(data[pos + 2]) << 16 | Int(data[pos + 3]) << 24
            var seq: UInt64 = 0
            for i in 0..<8 { seq |= UInt64(data[pos + 4 + i]) << UInt64(8 * i) }
            let sealed = Data(data[(pos + 12)..<(pos + 12 + length)])
            records.append((seq, try open(sealed, magic: "OCTLOG01", seq: seq)))
            pos += 12 + length
        }
        XCTAssertEqual(pos, data.count)
        XCTAssertEqual(records.map(\.seq), [3, 4], "records continue after the snapshot's sequence")
        for (record, expected) in zip(records, [TrafficStoreFixture.record3, TrafficStoreFixture.record4]) {
            var reader = ByteReader(record.plain)
            let count = try reader.count()
            XCTAssertEqual(count, expected.count)
            var decoded: [HistoryOperation] = []
            for _ in 0..<count { decoded.append(try HistoryOperation.decode(from: &reader)) }
            XCTAssertTrue(reader.atEnd)
            XCTAssertEqual(decoded, expected)
            var writer = ByteWriter()
            writer.uv(UInt64(expected.count))
            for op in expected { op.encode(into: &writer) }
            XCTAssertEqual(record.plain, writer.bytes, "re-encoding the operations gives the committed plaintext")
        }
        // Tags in the first record: 65 (open with helper and user), 33 + 2 (data with user); the second: 2 (rule match without user).
        XCTAssertEqual(records[0].plain[1], 65)
        XCTAssertEqual(records[1].plain[1], 2)
    }

    /// Pins invariants.md D36: recovery stops at the first torn record and truncates it, keeping the earlier one.
    func testTornTailOfCommittedJournalIsTruncated() async throws {
        let dir = try TrafficStoreFixture.copyOfGoldenStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logURL = dir.appendingPathComponent("traffic.log")
        let full = try Data(contentsOf: logURL)
        try full.dropLast(5).write(to: logURL)
        let counter = InMemoryGenerationCounter(3)
        let store = try PersistentTrafficHistory(
            directory: dir, key: key, durable: false, generationProtection: .custom(counter), clock: TrafficStoreFixture.clock)
        let recovery = await store.recovery
        XCTAssertEqual(recovery.replayedRecords, 1)
        XCTAssertGreaterThan(recovery.discardedTailBytes, 0)
        let size = try FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? Int
        XCTAssertEqual(size, full.count - 5 - recovery.discardedTailBytes)
        let generation = await store.generation
        XCTAssertEqual(generation, 3)
    }
}
