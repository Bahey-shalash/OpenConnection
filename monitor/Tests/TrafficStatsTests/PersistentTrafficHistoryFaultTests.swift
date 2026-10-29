import CryptoKit
import FileSystemPort
import PortsTestSupport
import XCTest

@testable import TrafficStats

/// DIP-MON-01: the store's files go through `FileSystem` and its journal handle through `JournalFiles`, so a failing read, replace,
/// counter write, append or reopen can be provoked one at a time and the recovery checked.
final class PersistentTrafficHistoryFaultTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/store")
    private var snapshot: URL { directory.appendingPathComponent("traffic.snapshot") }
    private var journal: URL { directory.appendingPathComponent("traffic.log") }
    private var counter: URL { directory.appendingPathComponent("traffic.generation") }
    private let files = InMemoryFileSystem()
    private lazy var journals = InMemoryJournalFiles(files)

    private func open(protection: GenerationProtection = .directoryFile, durable: Bool = false) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: directory, key: TrafficStoreFixture.key, configuration: HistoryConfiguration(), durable: durable, compactionThresholdBytes: 4096,
            generationProtection: protection, allowRollback: false, clock: TrafficStoreFixture.clock, fileSystem: files, journals: journals)
    }

    private func more(_ seconds: Int64) -> [TrafficEvent] {
        [.data(at: TrafficStoreFixture.t0 + seconds, connectionID: "c1", bytesIn: 1, bytesOut: 1)]
    }

    private func bytesIn(_ store: PersistentTrafficHistory) async -> UInt64 { await store.history.connections(scope: .all).first?.bytesIn ?? 0 }

    func testAFailedSnapshotWriteLeavesTheStoreAndItsGenerationAsTheyWere() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        let generation = await store.generation
        files.failNext(.replace, at: snapshot)
        do {
            try await store.compact()
            XCTFail("the compaction was meant to fail")
        } catch {}
        let after = await store.generation
        XCTAssertEqual(after, generation, "a compaction that wrote no snapshot is not a committed change")
        try await store.ingest(more(2))
        let reopened = try open()
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 11)
    }

    func testAFailedJournalReplaceAfterTheSnapshotKeepsAppendingToTheOldJournal() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        files.failNext(.replace, at: journal)
        do {
            try await store.compact()
            XCTFail("the compaction was meant to fail")
        } catch {}
        try await store.ingest(more(2))
        // The snapshot is new, the journal still holds records older than it (skipped) and the one appended since.
        let reopened = try open()
        let recovery = await reopened.recovery
        XCTAssertGreaterThan(recovery.skippedStaleRecords, 0)
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 11)
    }

    func testAJournalThatCannotBeReopenedAfterCompactionRefusesWritesUntilTheStoreIsReopened() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.open)
        do {
            try await store.compact()
            XCTFail("the reopen was meant to fail")
        } catch {}
        do {
            try await store.ingest(more(2))
            XCTFail("a journal that is not open must refuse appends")
        } catch {}
        let reopened = try open()
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 10, "only what was acknowledged is there")
    }

    func testATornAppendIsRepairedAndTheNextIngestSucceeds() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.tornAppend)
        do {
            try await store.ingest(more(2))
            XCTFail("the append was meant to fail")
        } catch {}
        try await store.ingest(more(3))
        let reopened = try open()
        let recovery = await reopened.recovery
        XCTAssertEqual(recovery.discardedTailBytes, 0, "the half record was cut off when the append failed")
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 11)
    }

    func testAnAppendWhoseRepairFailsToo() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.tornAppend)
        journals.failNext(.truncate)
        do {
            try await store.ingest(more(2))
            XCTFail("the append was meant to fail")
        } catch {}
        do {
            try await store.ingest(more(3))
            XCTFail("a journal whose repair failed must refuse appends")
        } catch {}
        // Recovery drops the torn tail itself.
        let reopened = try open()
        let recovery = await reopened.recovery
        XCTAssertGreaterThan(recovery.discardedTailBytes, 0)
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 10)
    }

    func testAFailedCounterWriteKeepsTheChangeAndIsRetriedByTheNextOne() async throws {
        let store = try open()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        files.failNext(.replace, at: counter)
        do {
            try await store.ingest(more(2))
            XCTFail("the counter write was meant to fail")
        } catch { XCTAssertEqual(error as? TrafficStatsError, .io("generation counter not updated; the change itself is committed")) }
        let committed = await store.generation
        try await store.ingest(more(3))
        let recorded = try FileGenerationCounter(url: counter, key: TrafficStoreFixture.key, fileSystem: files).load()
        let current = await store.generation
        XCTAssertEqual(recorded, current)
        XCTAssertGreaterThan(current, committed)
        // Nothing reads as a rollback.
        let reopened = try open()
        let reopenedBytes = await bytesIn(reopened)
        XCTAssertEqual(reopenedBytes, 12)
    }

    func testAnUnreadableCounterRefusesToOpenTheStore() async throws {
        _ = try open()
        files.failNext(.read, at: counter)
        XCTAssertThrowsError(try open()) { XCTAssertEqual($0 as? TrafficStatsError, .io("read counter")) }
    }

    func testTheCounterIsWrittenWithTheSameAtomicSyncedReplaceAsTheStoreFiles() async throws {
        let store = try open(durable: true)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        try await store.compact()
        let replacements = Dictionary(grouping: files.replacements, by: { $0.url.lastPathComponent })
        for name in ["traffic.generation", "traffic.snapshot", "traffic.log"] {
            let writes = try XCTUnwrap(replacements[name], name)
            XCTAssertTrue(writes.allSatisfy { $0.durable && $0.mode == 0o600 }, "\(name) is replaced with mode 0600 and synced with its directory")
        }
        let quiet = try open(durable: false)
        try await quiet.ingest(more(9))
        XCTAssertFalse(files.replacements.last { $0.url == counter }?.durable ?? true, "a store that does not sync does not sync its counter either")
    }
}
