import CryptoKit
import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The real file system, except that the next replace of one named file fails before or after its rename. The second is what a failed
/// directory sync looks like: the new file is in place and the caller is told it is not.
final class FaultyReplaceFileSystem: FileSystem, @unchecked Sendable {
    enum Point { case beforeRename, afterRename }

    private let live = LiveFileSystem()
    private let lock = NSLock()
    private var faults: [String: Point] = [:]

    func failNextReplace(of name: String, _ point: Point) { lock.withLock { faults[name] = point } }

    private func take(_ url: URL) -> Point? { lock.withLock { faults.removeValue(forKey: url.lastPathComponent) } }

    func replace(_ url: URL, mode: UInt16, durable: Bool, writing body: (any FileSink) throws -> Void) throws {
        let point = take(url)
        if point == .beforeRename { throw FileSystemError.io("refused before the rename", code: 28) }
        try live.replace(url, mode: mode, durable: durable, writing: body)
        if point == .afterRename { throw FileSystemError.io("directory sync failed", code: 5) }
    }
    func replace(_ url: URL, with data: Data, mode: UInt16, durable: Bool) throws(FileSystemError) {
        try live.replace(url, with: data, mode: mode, durable: durable)
    }
    func read(_ url: URL) throws(FileSystemError) -> Data { try live.read(url) }
    func exists(_ url: URL) -> Bool { live.exists(url) }
    func attributes(_ url: URL) throws(FileSystemError) -> FileAttributes { try live.attributes(url) }
    func list(_ directory: URL) throws(FileSystemError) -> [URL] { try live.list(directory) }
    func createDirectory(_ url: URL, mode: UInt16) throws(FileSystemError) { try live.createDirectory(url, mode: mode) }
    func copy(_ source: URL, to destination: URL) throws(FileSystemError) { try live.copy(source, to: destination) }
    func move(_ source: URL, to destination: URL) throws(FileSystemError) { try live.move(source, to: destination) }
    func swap(_ first: URL, _ second: URL) throws(FileSystemError) { try live.swap(first, second) }
    func moveAside(_ url: URL, suffix: String) throws(FileSystemError) -> URL? { try live.moveAside(url, suffix: suffix) }
    func remove(_ url: URL) throws(FileSystemError) { try live.remove(url) }
    func setMode(_ url: URL, mode: UInt16) throws(FileSystemError) { try live.setMode(url, mode: mode) }
}

/// BUG-MON-01: a failed compaction must not lose what is acknowledged after it. BUG-MON-02: a failed repair of a failed append.
extension PersistentTrafficHistoryTests {
    private func faultyStore(_ dir: URL, _ fileSystem: FaultyReplaceFileSystem, durable: Bool = false) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: HistoryConfiguration(), durable: durable,
            compactionThresholdBytes: 4 * 1024 * 1024, generationProtection: .directoryFile, allowRollback: false, clock: TrafficStoreFixture.clock,
            fileSystem: fileSystem, journals: LiveJournalFiles())
    }

    private func reopened(_ dir: URL) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock)
    }

    private func bytesIn(_ store: PersistentTrafficHistory) async -> UInt64? {
        await store.history.connections(scope: .all).first?.bytesIn
    }

    private var later: TrafficEvent { .data(at: TrafficStoreFixture.t0 + 2, connectionID: "c1", bytesIn: 1, bytesOut: 1) }

    /// Pins invariants.md K19: after a failed compaction recording goes on. Twice reopened, because the first open is what rewrites the
    /// journal, and the generation counter refuses a store that lost a record.
    @Test(
        "what is acknowledged after a failed compaction survives reopening",
        arguments: [
            ("traffic.snapshot", FaultyReplaceFileSystem.Point.beforeRename), ("traffic.snapshot", .afterRename),
            ("traffic.log", .beforeRename), ("traffic.log", .afterRename)
        ])
    func acknowledgedAfterAFailedCompactionSurvives(file: String, point: FaultyReplaceFileSystem.Point) async throws {
        let dir = try scratch.storeDirectory()
        let fileSystem = FaultyReplaceFileSystem()
        let store = try faultyStore(dir, fileSystem)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        fileSystem.failNextReplace(of: file, point)
        await #expect(throws: TrafficStatsError.self) { try await store.compact() }
        try await store.ingest([later])
        try await store.ingest([later])
        #expect(await bytesIn(store) == 12)
        let second = try reopened(dir)
        #expect(await bytesIn(second) == 12)
        let third = try reopened(dir)
        #expect(await bytesIn(third) == 12)
    }

    /// The journal was swapped but the directory entry is not on disk, so a power cut could bring the old journal back. A durable store
    /// must not acknowledge into the new one.
    @Test("a durable store refuses appends once the journal swap could not be synced")
    func durableStoreRefusesAppendsAfterAnUnsyncedJournalSwap() async throws {
        let dir = try scratch.storeDirectory()
        let fileSystem = FaultyReplaceFileSystem()
        let store = try faultyStore(dir, fileSystem, durable: true)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        fileSystem.failNextReplace(of: "traffic.log", .afterRename)
        await #expect(throws: TrafficStatsError.self) { try await store.compact() }
        await #expect(throws: TrafficStatsError.self) { try await store.ingest([later]) }
        #expect(await bytesIn(try reopened(dir)) == 10)
    }

    /// The journal that a failed swap left behind still holds what the snapshot replaced; the next write clears it out.
    @Test("a journal left with replaced records is compacted by the next write after reopening")
    func journalWithReplacedRecordsIsCompactedByTheNextWrite() async throws {
        let dir = try scratch.storeDirectory()
        let fileSystem = FaultyReplaceFileSystem()
        let store = try faultyStore(dir, fileSystem)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        fileSystem.failNextReplace(of: "traffic.log", .beforeRename)
        await #expect(throws: TrafficStatsError.self) { try await store.compact() }
        try await store.ingest([later])
        let second = try reopened(dir)
        #expect(await second.recovery.skippedStaleRecords > 0)
        try await second.ingest([later])
        #expect(await second.journalBytes == 8)
        #expect(await bytesIn(try reopened(dir)) == 12)
    }

    /// BUG-MON-02. A write that fails and cannot be repaired (the truncate fails too) closes the journal: a later append would land
    /// behind the torn record and recovery would drop it although it had been acknowledged.
    @Test("failed repair of a failed append refuses later appends until reopened")
    func failedRepairOfAFailedAppendRefusesLaterAppendsUntilReopened() async throws {
        let dir = try scratch.storeDirectory()
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: TrafficStoreFixture.clock)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        // A closed handle fails the write and the truncate alike.
        await store.closeJournalHandleForTesting()
        do {
            try await store.ingest([later])
            Issue.record("the append was meant to fail")
        } catch {}
        // The handle becomes usable again, as if the file system recovered. The journal must still stay closed.
        try await store.reopenJournalHandleForTesting()
        do {
            try await store.ingest([later])
            Issue.record("a journal whose repair failed must refuse appends")
        } catch {}
        // After a reopen only what was acknowledged is there.
        let again = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: TrafficStoreFixture.clock)
        let rows = await again.history.connections(scope: .all)
        #expect(rows.count == 1)
        #expect(rows.first?.bytesIn == 10)
    }
}
