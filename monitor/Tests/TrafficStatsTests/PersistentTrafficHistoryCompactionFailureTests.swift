import CryptoKit
import XCTest

@testable import TrafficStats

/// BUG-MON-01: a failed compaction leaves the actor with a closed journal handle.
final class PersistentTrafficHistoryCompactionFailureTests: XCTestCase {
    /// Pins invariants.md K19. The correct rule: after a failed compaction the next `ingest` still succeeds.
    func testIngestAfterAFailedCompactionStillSucceeds() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("octcompact-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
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
            XCTFail("the compaction was meant to fail")
        } catch {}
        var ingestError: Error?
        do {
            try await store.ingest([.data(at: TrafficStoreFixture.t0 + 2, connectionID: "c1", bytesIn: 1, bytesOut: 1)])
        } catch {
            ingestError = error
        }
        XCTExpectFailure("BUG-MON-01: a failed compaction closes the journal handle first, so every later ingest fails")
        XCTAssertNil(ingestError)
    }
}
