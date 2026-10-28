import XCTest
import CryptoKit
@testable import TrafficStats

private let t0: Int64 = 1_800_000_000
private let fixedClock: @Sendable () -> Int64 = { 1_900_000_000 }
private func ev(_ n: Int) -> [TrafficEvent] {
    [
        .open(at: t0 + Int64(n), connectionID: "c\(n)", codeIdentity: "app", host: "h.example.com", outcome: .allowed),
        .data(at: t0 + Int64(n), connectionID: "c\(n)", bytesIn: UInt64(n + 1), bytesOut: 0)
    ]
}

final class RollbackTests: XCTestCase {
    let key = SymmetricKey(size: .bits256)
    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("octroll-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }
    func openStore(_ dir: URL, protection: GenerationProtection = .directoryFile, allow: Bool = false) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(directory: dir, key: key, generationProtection: protection, allowRollback: allow, clock: fixedClock)
    }
    func read(_ dir: URL, _ name: String) throws -> Data { try Data(contentsOf: dir.appendingPathComponent(name)) }
    func write(_ d: Data, _ dir: URL, _ name: String) throws { try d.write(to: dir.appendingPathComponent(name)) }
    func assertRollback(_ body: () throws -> Void, recorded: UInt64? = nil, found: UInt64? = nil, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { e in
            guard case TrafficStatsError.rollbackDetected(let r, let f)? = e as? TrafficStatsError else {
                return XCTFail("expected rollbackDetected, got \(e)", line: line)
            }
            if let recorded { XCTAssertEqual(r, recorded, line: line) }
            if let found { XCTAssertEqual(f, found, line: line) }
            XCTAssertLessThan(f, r, line: line)
        }
    }

    // MARK: counter behavior

    func testGenerationGrowsWithEveryCommitAndSurvivesReopen() async throws {
        let dir = tempDir()
        let s = try openStore(dir)
        var g = await s.generation
        XCTAssertEqual(g, 0)
        try await s.ingest(ev(1))
        var g1 = await s.generation
        XCTAssertEqual(g1, 1)
        try await s.ingest(ev(2))
        g = await s.generation
        XCTAssertEqual(g, 2)
        try await s.recordRuleMatch(ruleID: "r", at: t0 + 3)
        g = await s.generation
        XCTAssertEqual(g, 3)
        try await s.compact()
        g = await s.generation
        XCTAssertEqual(g, 4, "a compaction is itself a commit")
        let hidden = try await s.hide(connectionIDs: ["c1"])
        XCTAssertEqual(hidden, 1)
        g1 = await s.generation
        XCTAssertEqual(g1, 5, "hide compacts, so it takes a generation")
        let r = try openStore(dir)
        g = await r.generation
        XCTAssertEqual(g, 5)
        try await r.ingest(ev(9))
        g = await r.generation
        XCTAssertEqual(g, 6)
        let rec = await r.recovery
        XCTAssertFalse(rec.generationCounterInitialized)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("traffic.generation").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testFirstRunInitialisesTheCounterAndOlderStoresAdoptIt() async throws {
        let dir = tempDir()
        let s = try openStore(dir, protection: .none)
        try await s.ingest(ev(1))
        try await s.ingest(ev(2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("traffic.generation").path), ".none writes no counter")
        let adopted = try openStore(dir)
        let rec = await adopted.recovery
        XCTAssertTrue(rec.generationCounterInitialized)
        let counter = FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key)
        XCTAssertEqual(try counter.load(), 2)
    }

    // MARK: detection

    func testRestoringAnOlderSnapshotAndJournalIsDetected() async throws {
        let dir = tempDir()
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
        assertRollback({ _ = try self.openStore(dir) }, recorded: newGen, found: 2)
        // The files were not changed by the failed open.
        XCTAssertEqual(try read(dir, "traffic.snapshot"), oldSnap)
    }

    func testRestoringOnlyTheJournalOrCuttingItsTailIsDetected() async throws {
        let dir = tempDir()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        let logAfterOne = try read(dir, "traffic.log")
        try await s.ingest(ev(2))
        try await s.ingest(ev(3))
        // Replace the journal by an older copy.
        let full = try read(dir, "traffic.log")
        try write(logAfterOne, dir, "traffic.log")
        assertRollback({ _ = try self.openStore(dir) }, recorded: 3, found: 1)
        // Cut the last record off cleanly (record boundary), which a plain torn-tail recovery would accept silently.
        try write(full.prefix(logAfterOne.count + (full.count - logAfterOne.count) / 2 + 0), dir, "traffic.log")
        XCTAssertThrowsError(try openStore(dir))
        // Without protection the same files open fine and silently lose records: this is the gap the counter closes.
        let silently = try openStore(dir, protection: .none)
        let g = await silently.generation
        XCTAssertLessThan(g, 3)
    }

    func testDeletingTheStoreFilesIsDetectedButAFreshDirectoryIsNot() async throws {
        let dir = tempDir()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("traffic.snapshot"))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("traffic.log"))
        assertRollback({ _ = try self.openStore(dir) }, recorded: 1, found: 0)
        _ = try openStore(tempDir())  // brand-new location: nothing recorded, no complaint
    }

    func testAcceptedRollbackIsReportedAndResetsTheCounter() async throws {
        let dir = tempDir()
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
        XCTAssertEqual(rec.acceptedRollbackFrom, 3)
        let h = await r.history
        XCTAssertEqual(h.connectionCount, 1)
        _ = try openStore(dir)  // the counter now matches; ordinary opens work again
    }

    func testCounterAheadOfDataByOneIsTreatedAsRollbackAndBehindIsHarmless() async throws {
        let dir = tempDir()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        try await s.ingest(ev(2))
        let counter = FileGenerationCounter(url: dir.appendingPathComponent("traffic.generation"), key: key)
        try counter.store(1)  // as if the process died after the journal write but before the counter write
        let r = try openStore(dir)
        let g = await r.generation
        XCTAssertEqual(g, 2)
        XCTAssertEqual(try counter.load(), 2, "catches up on open")
        try counter.store(3)
        assertRollback({ _ = try self.openStore(dir) }, recorded: 3, found: 2)
    }

    // MARK: counter file integrity

    func testCounterFileTamperingAndWrongKeyAreRejected() async throws {
        let dir = tempDir()
        let s = try openStore(dir)
        try await s.ingest(ev(1))
        let file = dir.appendingPathComponent("traffic.generation")
        let good = try Data(contentsOf: file)
        XCTAssertEqual(good.count, 48)
        var low = good
        low[8] = 0  // forge a lower generation
        try low.write(to: file)
        XCTAssertThrowsError(try openStore(dir)) { XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter authentication")) }
        try good.prefix(20).write(to: file)
        XCTAssertThrowsError(try openStore(dir)) { XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter")) }
        try good.write(to: file)
        _ = try openStore(dir)
        let other = FileGenerationCounter(url: file, key: SymmetricKey(size: .bits256))
        XCTAssertThrowsError(try other.load())
        // A wrong store key is still reported as such, before the counter file is consulted.
        XCTAssertThrowsError(try PersistentTrafficHistory(directory: dir, key: SymmetricKey(size: .bits256), clock: fixedClock)) {
            XCTAssertEqual($0 as? TrafficStatsError, .wrongKeyOrCorrupt)
        }
    }

    // MARK: custom stores and limits

    func testExternalCounterSurvivesAWholeDirectoryRestoreWhereTheDirectoryFileDoesNot() async throws {
        // Whole-directory restore with the in-directory counter: undetectable by design.
        let dirA = tempDir()
        let a = try openStore(dirA)
        try await a.ingest(ev(1))
        let backupA = tempDir()
        try FileManager.default.copyItem(at: dirA, to: backupA)
        try await a.ingest(ev(2))
        try await a.ingest(ev(3))
        try FileManager.default.removeItem(at: dirA)
        try FileManager.default.copyItem(at: backupA, to: dirA)
        let restoredA = try openStore(dirA)
        let ga = await restoredA.generation
        XCTAssertEqual(ga, 1, "documented limit: the counter file was restored with the data")

        // The same restore with a counter kept elsewhere is caught.
        let external = InMemoryGenerationCounter()
        let dirB = tempDir()
        let b = try openStore(dirB, protection: .custom(external))
        try await b.ingest(ev(1))
        let backupB = tempDir()
        try FileManager.default.copyItem(at: dirB, to: backupB)
        try await b.ingest(ev(2))
        try await b.ingest(ev(3))
        try FileManager.default.removeItem(at: dirB)
        try FileManager.default.copyItem(at: backupB, to: dirB)
        assertRollback({ _ = try self.openStore(dirB, protection: .custom(external)) }, recorded: 3, found: 1)
    }

    func testFailingCounterStoreSurfacesButTheChangeIsCommitted() async throws {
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
        let dir = tempDir()
        let s = try openStore(dir, protection: .custom(flaky))
        try await s.ingest(ev(1))
        box.fail = true
        do {
            try await s.ingest(ev(2))
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? TrafficStatsError, .io("generation counter not updated; the change itself is committed")) }
        let h = await s.history
        XCTAssertEqual(h.connectionCount, 2, "applied in memory and journaled")
        box.fail = false
        try await s.ingest(ev(3))  // the next successful commit catches the counter up
        XCTAssertEqual(try flaky.load(), 3)
        let reopened = try openStore(dir, protection: .custom(flaky))
        let n = await reopened.history.connectionCount
        XCTAssertEqual(n, 3)
    }

    func testRollbackDoesNotTriggerOnOrdinaryCrashRecoveryOfATornTail() async throws {
        let dir = tempDir()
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
        XCTAssertGreaterThan(rec.discardedTailBytes, 0)
        let g = await r.generation
        XCTAssertEqual(g, 2)
    }
}
