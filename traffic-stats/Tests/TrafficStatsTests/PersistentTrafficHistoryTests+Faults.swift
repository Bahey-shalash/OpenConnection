import CryptoKit
import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import TrafficStats

/// DIP-MON-01: the store's files go through `FileSystem` and its journal handle through `JournalFiles`, so a failing read, replace,
/// counter write, append or reopen can be provoked one at a time and the recovery checked.
extension PersistentTrafficHistoryTests {
    private var directory: URL { URL(fileURLWithPath: "/store") }

    private var snapshot: URL { directory.appendingPathComponent("traffic.snapshot") }

    private var journal: URL { directory.appendingPathComponent("traffic.log") }

    private var counter: URL { directory.appendingPathComponent("traffic.generation") }

    private func openFaulty(protection: GenerationProtection = .directoryFile, durable: Bool = false) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: directory, key: TrafficStoreFixture.key, configuration: HistoryConfiguration(), durable: durable, compactionThresholdBytes: 4096,
            generationProtection: protection, allowRollback: false, clock: TrafficStoreFixture.clock, fileSystem: files, journals: journals)
    }

    private func more(_ seconds: Int64) -> [TrafficEvent] {
        [.data(at: TrafficStoreFixture.t0 + seconds, connectionID: "c1", bytesIn: 1, bytesOut: 1)]
    }

    private func bytesIn(_ store: PersistentTrafficHistory) async -> UInt64 { await store.history.connections(scope: .all).first?.bytesIn ?? 0 }

    @Test("a failed snapshot write leaves the store and its generation as they were")
    func aFailedSnapshotWriteLeavesTheStoreAndItsGenerationAsTheyWere() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        let generation = await store.generation
        files.failNext(.replace, at: snapshot)
        do {
            try await store.compact()
            Issue.record("the compaction was meant to fail")
        } catch {}
        let after = await store.generation
        #expect(after == generation, "a compaction that wrote no snapshot is not a committed change")
        try await store.ingest(more(2))
        let reopened = try openFaulty()
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 11)
    }

    @Test("a failed journal replace after the snapshot keeps appending to the old journal")
    func aFailedJournalReplaceAfterTheSnapshotKeepsAppendingToTheOldJournal() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        files.failNext(.replace, at: journal)
        do {
            try await store.compact()
            Issue.record("the compaction was meant to fail")
        } catch {}
        try await store.ingest(more(2))
        // The snapshot is new, the journal still holds records older than it (skipped) and the one appended since.
        let reopened = try openFaulty()
        let recovery = await reopened.recovery
        #expect(recovery.skippedStaleRecords > 0)
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 11)
    }

    @Test("a journal that cannot be reopened after compaction refuses writes until the store is reopened")
    func aJournalThatCannotBeReopenedAfterCompactionRefusesWritesUntilTheStoreIsReopened() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.open)
        do {
            try await store.compact()
            Issue.record("the reopen was meant to fail")
        } catch {}
        do {
            try await store.ingest(more(2))
            Issue.record("a journal that is not open must refuse appends")
        } catch {}
        let reopened = try openFaulty()
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 10, "only what was acknowledged is there")
    }

    @Test("a torn append is repaired and the next ingest succeeds")
    func aTornAppendIsRepairedAndTheNextIngestSucceeds() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.tornAppend)
        do {
            try await store.ingest(more(2))
            Issue.record("the append was meant to fail")
        } catch {}
        try await store.ingest(more(3))
        let reopened = try openFaulty()
        let recovery = await reopened.recovery
        #expect(recovery.discardedTailBytes == 0, "the half record was cut off when the append failed")
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 11)
    }

    @Test("an append whose repair fails too refuses later appends")
    func anAppendWhoseRepairFailsTooRefusesLaterAppends() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        journals.failNext(.tornAppend)
        journals.failNext(.truncate)
        do {
            try await store.ingest(more(2))
            Issue.record("the append was meant to fail")
        } catch {}
        do {
            try await store.ingest(more(3))
            Issue.record("a journal whose repair failed must refuse appends")
        } catch {}
        // Recovery drops the torn tail itself.
        let reopened = try openFaulty()
        let recovery = await reopened.recovery
        #expect(recovery.discardedTailBytes > 0)
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 10)
    }

    @Test("a failed counter write keeps the change and is retried by the next one")
    func aFailedCounterWriteKeepsTheChangeAndIsRetriedByTheNextOne() async throws {
        let store = try openFaulty()
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        files.failNext(.replace, at: counter)
        do {
            try await store.ingest(more(2))
            Issue.record("the counter write was meant to fail")
        } catch { #expect((error as? TrafficStatsError) == .io("generation counter not updated; the change itself is committed")) }
        let committed = await store.generation
        try await store.ingest(more(3))
        let recorded = try FileGenerationCounter(url: counter, key: TrafficStoreFixture.key, fileSystem: files).load()
        let current = await store.generation
        #expect(recorded == current)
        #expect(current > committed)
        // Nothing reads as a rollback.
        let reopened = try openFaulty()
        let reopenedBytes = await bytesIn(reopened)
        #expect(reopenedBytes == 12)
    }

    @Test("an unreadable counter refuses to open the store")
    func anUnreadableCounterRefusesToOpenTheStore() async throws {
        _ = try openFaulty()
        files.failNext(.read, at: counter)
        #expect(throws: TrafficStatsError.io("read counter")) { try openFaulty() }
    }

    @Test("the counter is written with the same atomic synced replace as the store files")
    func theCounterIsWrittenWithTheSameAtomicSyncedReplaceAsTheStoreFiles() async throws {
        let store = try openFaulty(durable: true)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        try await store.compact()
        let replacements = Dictionary(grouping: files.replacements, by: { $0.url.lastPathComponent })
        for name in ["traffic.generation", "traffic.snapshot", "traffic.log"] {
            let writes = try #require(replacements[name], "\(name)")
            #expect(writes.allSatisfy { $0.durable && $0.mode == 0o600 }, "\(name) is replaced with mode 0600 and synced with its directory")
        }
        let quiet = try openFaulty(durable: false)
        try await quiet.ingest(more(9))
        #expect(!(files.replacements.last { $0.url == counter }?.durable ?? true), "a store that does not sync does not sync its counter either")
    }
}
