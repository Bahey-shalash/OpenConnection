import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats
import TrafficStatsTestSupport

private let t0: Int64 = 1_800_000_000

private func ev(_ n: Int) -> [TrafficEvent] {
    [
        .open(at: t0 + Int64(n), connectionID: "c\(n)", codeIdentity: "app", host: "h.example.com", outcome: .allowed),
        .data(at: t0 + Int64(n), connectionID: "c\(n)", bytesIn: UInt64(n + 1), bytesOut: 0)
    ]
}

/// Rollback detection (the generation counter): restored older files, a counter ahead of the data, and the counter's own integrity.
extension PersistentTrafficHistoryTests {
    private func openStore(_ dir: URL, protection: GenerationProtection = .directoryFile, allow: Bool = false) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: dir, key: key, generationProtection: protection, allowRollback: allow, clock: TrafficStoreFixture.clock)
    }

    private func read(_ dir: URL, _ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }

    private func write(_ d: Data, _ dir: URL, _ name: String) throws { try d.write(to: dir.appendingPathComponent(name)) }

    private func expectRollback(
        _ body: () throws -> Void, recorded: UInt64? = nil, found: UInt64? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let error = #expect(throws: TrafficStatsError.self, sourceLocation: sourceLocation) { try body() }
        guard case .rollbackDetected(let r, let f)? = error else {
            Issue.record("expected rollbackDetected, got \(String(describing: error))", sourceLocation: sourceLocation)
            return
        }
        if let recorded { #expect(r == recorded, sourceLocation: sourceLocation) }
        if let found { #expect(f == found, sourceLocation: sourceLocation) }
        #expect(f < r, sourceLocation: sourceLocation)
    }

    @Test("generation grows with every commit and survives reopen")
    func generationGrowsWithEveryCommitAndSurvivesReopen() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        var g = await s.generation
        #expect(g == 0)
        try await s.ingest(ev(1))
        var g1 = await s.generation
        #expect(g1 == 1)
        try await s.ingest(ev(2))
        g = await s.generation
        #expect(g == 2)
        try await s.recordRuleMatch(ruleID: "r", at: t0 + 3)
        g = await s.generation
        #expect(g == 3)
        try await s.compact()
        g = await s.generation
        #expect(g == 4, "a compaction is itself a commit")
        let hidden = try await s.hide(connectionIDs: ["c1"])
        #expect(hidden == 1)
        g1 = await s.generation
        #expect(g1 == 5, "hide compacts, so it takes a generation")
        let r = try openStore(dir)
        g = await r.generation
        #expect(g == 5)
        try await r.ingest(ev(9))
        g = await r.generation
        #expect(g == 6)
        let rec = await r.recovery
        #expect(!rec.generationCounterInitialized)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("traffic.generation").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("first run initialises the counter and older stores adopt it")
    func firstRunInitialisesTheCounterAndOlderStoresAdoptIt() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir, protection: .none)
        try await s.ingest(ev(1))
        try await s.ingest(ev(2))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("traffic.generation").path), ".none writes no counter")
        let adopted = try openStore(dir)
        let rec = await adopted.recovery
        #expect(rec.generationCounterInitialized)
        let counter = FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key)
        #expect(try counter.load() == 2)
    }

    @Test("restoring an older snapshot and journal is detected")
    func restoringAnOlderSnapshotAndJournalIsDetected() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try await s.compact()
        let oldSnap = try read(dir, "traffic.snapshot")
        let oldLog = try read(dir, "traffic.log")
        try await s.ingest(ev(2))
        try await s.ingest(ev(3))
        let newGen = await s.generation
        try write(oldSnap, dir, "traffic.snapshot")
        try write(oldLog, dir, "traffic.log")
        expectRollback({ _ = try self.openStore(dir) }, recorded: newGen, found: 2)
        // The files were not changed by the failed open.
        #expect(try read(dir, "traffic.snapshot") == oldSnap)
    }

    @Test("restoring only the journal or cutting its tail is detected")
    func restoringOnlyTheJournalOrCuttingItsTailIsDetected() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        let logAfterOne = try read(dir, "traffic.log")
        try await s.ingest(ev(2))
        try await s.ingest(ev(3))
        // Replace the journal by an older copy.
        let full = try read(dir, "traffic.log")
        try write(logAfterOne, dir, "traffic.log")
        expectRollback({ _ = try self.openStore(dir) }, recorded: 3, found: 1)
        // Cut the last record off cleanly (record boundary), which a plain torn-tail recovery would accept silently.
        try write(full.prefix(logAfterOne.count + (full.count - logAfterOne.count) / 2 + 0), dir, "traffic.log")
        #expect(throws: (any Error).self) { try openStore(dir) }
        // Without protection the same files open fine and silently lose records: this is the gap the counter closes.
        let silently = try openStore(dir, protection: .none)
        let g = await silently.generation
        #expect(g < 3)
    }

    @Test("deleting the store files is detected but a fresh directory is not")
    func deletingTheStoreFilesIsDetectedButAFreshDirectoryIsNot() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("traffic.snapshot"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("traffic.log"))
        expectRollback({ _ = try self.openStore(dir) }, recorded: 1, found: 0)
        _ = try openStore(try scratch.storeDirectory())  // brand-new location: nothing recorded, no complaint
    }

    @Test("accepted rollback is reported and resets the counter")
    func acceptedRollbackIsReportedAndResetsTheCounter() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try await s.compact()
        let oldSnap = try read(dir, "traffic.snapshot")
        let oldLog = try read(dir, "traffic.log")
        try await s.ingest(ev(2))
        try write(oldSnap, dir, "traffic.snapshot")
        try write(oldLog, dir, "traffic.log")
        let r = try openStore(dir, allow: true)
        let rec = await r.recovery
        #expect(rec.acceptedRollbackFrom == 3)
        let h = await r.history
        #expect(h.connectionCount == 1)
        _ = try openStore(dir)  // the counter now matches; ordinary opens work again
    }

    @Test("counter ahead of data by one is treated as rollback and behind is harmless")
    func counterAheadOfDataByOneIsTreatedAsRollbackAndBehindIsHarmless() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try await s.ingest(ev(2))
        let counter = FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key)
        try counter.store(1)  // as if the process died after the journal write but before the counter write
        let r = try openStore(dir)
        let g = await r.generation
        #expect(g == 2)
        #expect(try counter.load() == 2, "catches up on open")
        try counter.store(3)
        expectRollback({ _ = try self.openStore(dir) }, recorded: 3, found: 2)
    }

    @Test("counter file tampering and wrong key are rejected")
    func counterFileTamperingAndWrongKeyAreRejected() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        let file = dir.appendingPathComponent("traffic.generation")
        let good = try Data(contentsOf: file)
        #expect(good.count == 48)
        var low = good
        low[8] = 0  // forge a lower generation
        try low.write(to: file)
        #expect(throws: TrafficStatsError.corrupt("generation counter authentication")) { try openStore(dir) }
        try good.prefix(20).write(to: file)
        #expect(throws: TrafficStatsError.corrupt("generation counter")) { try openStore(dir) }
        try good.write(to: file)
        _ = try openStore(dir)
        let other = FileGenerationCounter(url: file, key: SymmetricKey(size: .bits256))
        #expect(throws: (any Error).self) { try other.load() }
        // A wrong store key is still reported as such, before the counter file is consulted.
        #expect(throws: TrafficStatsError.wrongKeyOrCorrupt) {
            try PersistentTrafficHistory(directory: dir, key: SymmetricKey(size: .bits256), clock: TrafficStoreFixture.clock)
        }
    }

    @Test("external counter survives a whole directory restore where the directory file does not")
    func externalCounterSurvivesAWholeDirectoryRestoreWhereTheDirectoryFileDoesNot() async throws {
        // Whole-directory restore with the in-directory counter: undetectable by design.
        let dirA = try scratch.storeDirectory()
        let a = try openStore(dirA)
        try await a.ingest(ev(1))
        let backupA = try scratch.storeDirectory()
        try FileManager.default.copyItem(at: dirA, to: backupA)
        try await a.ingest(ev(2))
        try await a.ingest(ev(3))
        try FileManager.default.removeItem(at: dirA)
        try FileManager.default.copyItem(at: backupA, to: dirA)
        let restoredA = try openStore(dirA)
        let ga = await restoredA.generation
        #expect(ga == 1, "documented limit: the counter file was restored with the data")

        // The same restore with a counter kept elsewhere is caught.
        let external = InMemoryGenerationCounter()
        let dirB = try scratch.storeDirectory()
        let b = try openStore(dirB, protection: .custom(external))
        try await b.ingest(ev(1))
        let backupB = try scratch.storeDirectory()
        try FileManager.default.copyItem(at: dirB, to: backupB)
        try await b.ingest(ev(2))
        try await b.ingest(ev(3))
        try FileManager.default.removeItem(at: dirB)
        try FileManager.default.copyItem(at: backupB, to: dirB)
        expectRollback({ _ = try self.openStore(dirB, protection: .custom(external)) }, recorded: 3, found: 1)
    }

    @Test("failing counter store surfaces but the change is committed")
    func failingCounterStoreSurfacesButTheChangeIsCommitted() async throws {
        struct Flaky: GenerationCounterStore {
            let inner = InMemoryGenerationCounter()
            let failures: FailureBox
            func load() throws -> UInt64? { try inner.load() }
            func store(_ g: UInt64) throws {
                if failures.fail { throw TrafficStatsError.io("disk full") }
                try inner.store(g)
            }
        }
        final class FailureBox: @unchecked Sendable { var fail = false }
        let box = FailureBox()
        let flaky = Flaky(failures: box)
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir, protection: .custom(flaky))
        try await s.ingest(ev(1))
        box.fail = true
        do {
            try await s.ingest(ev(2))
            Issue.record("expected an error")
        } catch { #expect((error as? TrafficStatsError) == .io("generation counter not updated; the change itself is committed")) }
        let h = await s.history
        #expect(h.connectionCount == 2, "applied in memory and journaled")
        box.fail = false
        try await s.ingest(ev(3))  // the next successful commit catches the counter up
        #expect(try flaky.load() == 3)
        let reopened = try openStore(dir, protection: .custom(flaky))
        let n = await reopened.history.connectionCount
        #expect(n == 3)
    }

    @Test("rollback does not trigger on ordinary crash recovery of a torn tail")
    func rollbackDoesNotTriggerOnOrdinaryCrashRecoveryOfATornTail() async throws {
        let dir = try scratch.storeDirectory()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try await s.ingest(ev(2))
        // A half-written record after the last committed one (counter was never advanced for it).
        let fh = try FileHandle(forWritingTo: dir.appendingPathComponent("traffic.log"))
        try fh.seekToEnd()
        try fh.write(contentsOf: Data([0x40, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3]))
        try fh.close()
        let r = try openStore(dir)
        let rec = await r.recovery
        #expect(rec.discardedTailBytes > 0)
        let g = await r.generation
        #expect(g == 2)
    }
}
