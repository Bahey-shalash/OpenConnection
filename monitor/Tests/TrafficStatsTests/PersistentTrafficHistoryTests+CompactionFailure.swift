import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// BUG-MON-01: a failed compaction leaves the actor with a closed journal handle. BUG-MON-02: a failed repair of a failed append.
extension PersistentTrafficHistoryTests {
    /// Pins invariants.md K19. The correct rule: after a failed compaction the next `ingest` still succeeds.
    @Test("ingest after a failed compaction still succeeds")
    func ingestAfterAFailedCompactionStillSucceeds() async throws {
        let dir = try scratch.storeDirectory()
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: TrafficStoreFixture.clock)
        try await store.ingest(TrafficStoreFixture.beforeSnapshot)
        // Fault injection: the snapshot can be written, but the fresh journal cannot replace `traffic.log` (it is a non-empty directory).
        let log = dir.appendingPathComponent("traffic.log")
        try FileManager.default.removeItem(at: log)
        try FileManager.default.createDirectory(at: log, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: log.appendingPathComponent("blocker"))
        do {
            try await store.compact()
            Issue.record("the compaction was meant to fail")
        } catch {}
        var ingestError: Error?
        do {
            try await store.ingest([.data(at: TrafficStoreFixture.t0 + 2, connectionID: "c1", bytesIn: 1, bytesOut: 1)])
        } catch {
            ingestError = error
        }
        #expect(ingestError == nil)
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
        let second = TrafficEvent.data(at: TrafficStoreFixture.t0 + 2, connectionID: "c1", bytesIn: 1, bytesOut: 1)
        do {
            try await store.ingest([second])
            Issue.record("the append was meant to fail")
        } catch {}
        // The handle becomes usable again, as if the file system recovered. The journal must still stay closed.
        try await store.reopenJournalHandleForTesting()
        do {
            try await store.ingest([second])
            Issue.record("a journal whose repair failed must refuse appends")
        } catch {}
        // After a reopen only what was acknowledged is there.
        let reopened = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: TrafficStoreFixture.clock)
        let rows = await reopened.history.connections(scope: .all)
        #expect(rows.count == 1)
        #expect(rows.first?.bytesIn == 10)
    }
}
