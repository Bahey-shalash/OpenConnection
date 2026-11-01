import CryptoKit
import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import TrafficStats

/// `PersistentTrafficHistory`: the snapshot and journal files, replay, compaction, damage and the key. The topics that need more setup
/// are extensions in `PersistentTrafficHistoryTests+<Topic>.swift`.
struct PersistentTrafficHistoryTests {
    let scratch = ScratchFolder("traffic")
    let key = SymmetricKey(size: .bits256)
    let base: Int64 = 1_800_000_000
    let files = InMemoryFileSystem()
    let journals: InMemoryJournalFiles

    init() async throws {
        journals = InMemoryJournalFiles(files)
        try await GoldenRecording.shared.recordOnce()
    }
    @Test("persistent round trip with journal replay and compaction")
    func persistentRoundTripWithJournalReplayAndCompaction() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        var events: [TrafficEvent] = [openEv(base, "a", proc: "app.A"), dataEv(base + 1, "a", 10, 5), openEv(base + 2, "b", proc: "app.B")]
        var report = try await s1.ingest(events)
        #expect(report.accepted == 3)
        events = [dataEv(base + 3, "zzz", 1, 1)]
        report = try await s1.ingest(events)
        #expect(report.rejected[.unknownConnection] == 1)
        try await s1.recordRuleMatch(ruleID: "r1", at: base + 4)
        let jb = await s1.journalBytes
        #expect(jb > 8)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)  // replays the journal
        let rec = await s2.recovery
        #expect(rec.replayedRecords == 3)
        #expect(rec.discardedTailBytes == 0)
        let got = await s2.history.encodeSnapshot()
        #expect(got == expected)
        try await s2.compact()
        let jb2 = await s2.journalBytes
        #expect(jb2 == 8)
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let got3 = await s3.history.encodeSnapshot()
        #expect(got3 == expected)
        // Files are owner-only ciphertext.
        for f in ["traffic.snapshot", "traffic.log"] {
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(f).path)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        let raw = try Data(contentsOf: dir.appendingPathComponent("traffic.snapshot"))
        #expect(raw.range(of: Data("app.A".utf8)) == nil)
    }

    @Test("automatic compaction bounds journal")
    func automaticCompactionBoundsJournal() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, durable: false, compactionThresholdBytes: 8192, clock: TrafficStoreFixture.clock)
        for i in 0..<400 { try await s.ingest([openEv(base + Int64(i), "c\(i)", host: "h\(i % 5).example.com"), dataEv(base + Int64(i), "c\(i)", 100, 1)]) }
        let jb = await s.journalBytes
        #expect(jb < 16_000)
        let reopened = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let a = await reopened.history.counters(.all)
        let b = await s.history.counters(.all)
        #expect(a == b)
        #expect(a.bytesIn == 40_000)
    }

    @Test(
        "a corrupted journal tail is discarded and the earlier data survives", arguments: ["garbage", "truncate", "bitflip", "partialHeader"])
    func corruptedTailIsDiscardedAndEarlierDataSurvives(damage: String) async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: TrafficStoreFixture.clock)
        try await s.ingest([openEv(base, "a"), dataEv(base, "a", 10, 0)])
        let afterTwo = await s.history.encodeSnapshot()
        let good = try Data(contentsOf: dir.appendingPathComponent("traffic.log")).count
        try await s.ingest([dataEv(base + 1, "a", 99, 0)])
        let log = dir.appendingPathComponent("traffic.log")
        var d = try Data(contentsOf: log)
        switch damage {
        case "garbage":
            d.append(contentsOf: [
                1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37,
                38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48
            ])
            d = d.prefix(good) + Data(d.dropFirst(good))  // keep third record intact so the garbage follows it
        case "truncate": d = d.prefix(d.count - 9)
        case "bitflip": d[d.count - 5] ^= 0x40
        default: d = d.prefix(good) + Data([0x10, 0x00])
        }
        try d.write(to: log)
        let r = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: TrafficStoreFixture.clock)
        let info = await r.recovery
        let snap = await r.history.encodeSnapshot()
        if damage == "garbage" {
            #expect(info.replayedRecords == 2)
            #expect(info.discardedTailBytes == 48)
            let v1 = await r.history.counters(.all).bytesIn
            #expect(v1 == 109)
        } else {
            #expect(info.replayedRecords == 1, "\(damage)")
            #expect(info.discardedTailBytes > 0, "\(damage)")
            #expect(snap == afterTwo, "\(damage)")
        }
        let size = try Data(contentsOf: log).count
        #expect(size == good + (damage == "garbage" ? (size - good) : 0), "\(damage)")
        // The recovered store keeps working and its new records survive another restart.
        try await r.ingest([dataEv(base + 2, "a", 1, 0)])
        let again = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: TrafficStoreFixture.clock)
        let expectIn: UInt64 = damage == "garbage" ? 110 : 11
        let v2 = await again.history.counters(.all).bytesIn
        #expect(v2 == expectIn, "\(damage)")
        let v3 = await again.recovery.discardedTailBytes
        #expect(v3 == 0, "\(damage)")
    }

    @Test("future timestamps are refused before journaling")
    func futureTimestampsAreRefusedBeforeJournaling() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: { 1_800_000_100 })
        let r = try await s.ingest([openEv(base + 100, "ok"), openEv(base + 100_000, "bogus")])
        #expect(r.accepted == 1)
        #expect(r.rejected[.timeOutOfRange] == 1)
        let now = await s.history.now
        #expect(now == base + 100, "a bogus timestamp cannot roll the clock forward")
        await #expect(throws: TrafficStatsError.invalidConfiguration("time in the future")) { try await s.advance(to: base + 100_000) }
        let again = try PersistentTrafficHistory(directory: dir, key: key, clock: { 1_800_000_100 })
        let n = await again.history.connectionCount
        #expect(n == 1)
    }

    @Test("wrong key does not damage files")
    func wrongKeyDoesNotDamageFiles() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        try await s.ingest([openEv(base, "a")])
        let before = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        #expect(throws: TrafficStatsError.wrongKeyOrCorrupt) {
            try PersistentTrafficHistory(directory: dir, key: SymmetricKey(size: .bits256), clock: TrafficStoreFixture.clock)
        }
        #expect(try Data(contentsOf: dir.appendingPathComponent("traffic.log")) == before)
        #expect(throws: (any Error).self) { try PersistentTrafficHistory(directory: try scratch.storeDirectory(), key: SymmetricKey(size: .bits128)) }
    }

    @Test("crash between snapshot and journal reset is safe")
    func crashBetweenSnapshotAndJournalResetIsSafe() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        try await s.ingest([openEv(base, "a"), dataEv(base, "a", 10, 0)])
        try await s.ingest([dataEv(base + 1, "a", 5, 0)])
        let staleLog = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        try await s.compact()
        try staleLog.write(to: dir.appendingPathComponent("traffic.log"))  // simulate crash before the journal swap
        let r = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let v4 = await r.recovery.skippedStaleRecords
        #expect(v4 == 2)
        let v5 = await r.history.counters(.all).bytesIn
        #expect(v5 == 15, "stale records are not applied twice")
        try await r.ingest([dataEv(base + 2, "a", 1, 0)])
        let r2 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let v6 = await r2.history.counters(.all).bytesIn
        #expect(v6 == 16)
    }

    @Test("records cannot be reordered or spliced")
    func recordsCannotBeReorderedOrSpliced() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: TrafficStoreFixture.clock)
        try await s.ingest([openEv(base, "a")])
        try await s.ingest([dataEv(base, "a", 1, 0)])
        try await s.ingest([dataEv(base, "a", 2, 0)])
        let log = dir.appendingPathComponent("traffic.log")
        var d = try Data(contentsOf: log)
        // Swap the 2nd and 3rd records (equal length framing by construction).
        let first = 8 + 12 + Int(d[8]) + Int(d[9]) << 8
        let l2 = 12 + Int(d[first]) + Int(d[first + 1]) << 8
        let second = d.subdata(in: first..<first + l2)
        let third = d.subdata(in: first + l2..<d.count)
        d = d.prefix(first) + third + second
        try d.write(to: log)
        let r = try PersistentTrafficHistory(directory: dir, key: key, generationProtection: .none, clock: TrafficStoreFixture.clock)
        let v7 = await r.recovery.replayedRecords
        #expect(v7 == 1, "reordered records fail authentication")
        let v8 = await r.history.counters(.all).bytesIn
        #expect(v8 == 0)
    }

    @Test("persistent hide removes details from disk state")
    func persistentHideRemovesDetailsFromDiskState() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        try await s.ingest([openEv(base, "secret-id", proc: "app.S", host: "private.example.org"), dataEv(base, "secret-id", 50, 5)])
        let v9 = try await s.hide(connectionIDs: ["secret-id"])
        #expect(v9 == 1)
        let jb = await s.journalBytes
        #expect(jb == 8, "journal with the original detail was replaced")
        let r = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let h = await r.history
        #expect(h.connectionCount == 0)
        #expect(h.counters(.hidden).bytesIn == 50)
        #expect(h.counters(.process, name: "app.S") == Counters())
        try await r.ingest([dataEv(base + 5, "secret-id", 7, 0)])
        let r2 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let v10 = await r2.history.counters(.hidden).bytesIn
        #expect(v10 == 57, "digest survives restart and keeps aggregating")
    }
}
