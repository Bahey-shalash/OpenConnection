import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Erasing the history (history-store-design.md, section 9, answer 2): the erase is durable, so a restart finds nothing of it, and the
/// older store files are refused afterwards.
extension PersistentTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    private func openStore(_ dir: URL) throws -> PersistentTrafficHistory {
        try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: EraseHistoryFakes.configuration, durable: false, clock: TrafficStoreFixture.clock)
    }

    @Test("after an erase and a restart nothing is left except the rule usage")
    func afterAnEraseAndARestartNothingIsLeftExceptTheRuleUsage() async throws {
        let dir = try scratch.storeDirectory()
        let store = try openStore(dir)
        try await store.ingest(EraseHistoryFakes.events)
        try await store.hide(connectionIDs: ["c3"], userID: 0)
        try await store.recordRuleMatch(ruleID: "r1", at: t0 + 5)
        let before = await store.generation
        let erased = try await store.eraseHistory(includingRuleUsage: false)
        #expect(erased.connections == 2)
        let after = await store.generation
        #expect(after > before, "the erase takes a generation, so an older copy of the store is detected")
        let journal = await store.journalBytes
        #expect(journal == 8, "the journal holds no record of the erased history")
        let reopened = try openStore(dir)
        let h = await reopened.history
        EraseHistoryFakes.expectNothingNamedIsLeft(h)
        #expect(h.ruleUsage("r1")?.matchCount == 2)
        #expect(h.ruleUsage("r2")?.matchCount == 1)
    }

    @Test("after an erase of the rule usage and a restart the store is empty")
    func afterAnEraseOfTheRuleUsageAndARestartTheStoreIsEmpty() async throws {
        let dir = try scratch.storeDirectory()
        let store = try openStore(dir)
        try await store.ingest(EraseHistoryFakes.events)
        _ = try await store.eraseHistory(includingRuleUsage: true)
        let h = await (try openStore(dir)).history
        EraseHistoryFakes.expectNothingNamedIsLeft(h)
        #expect(h.allRuleUsage().isEmpty)
    }

    @Test("the older store files are refused after the erase")
    func theOlderStoreFilesAreRefusedAfterTheErase() async throws {
        let dir = try scratch.storeDirectory()
        let store = try openStore(dir)
        try await store.ingest(EraseHistoryFakes.events)
        let snapshot = try Data(contentsOf: dir.appendingPathComponent("traffic.snapshot"))
        let log = try Data(contentsOf: dir.appendingPathComponent("traffic.log"))
        _ = try await store.eraseHistory(includingRuleUsage: false)
        try snapshot.write(to: dir.appendingPathComponent("traffic.snapshot"))
        try log.write(to: dir.appendingPathComponent("traffic.log"))
        let error = #expect(throws: TrafficStatsError.self) { try openStore(dir) }
        guard case .rollbackDetected? = error else {
            Issue.record("expected a rollback, got \(String(describing: error))")
            return
        }
    }

    @Test("traffic after the erase is kept across a restart")
    func trafficAfterTheEraseIsKeptAcrossARestart() async throws {
        let dir = try scratch.storeDirectory()
        let store = try openStore(dir)
        try await store.ingest(EraseHistoryFakes.events)
        _ = try await store.eraseHistory(includingRuleUsage: false)
        try await store.ingest([.open(at: t0 + 20, connectionID: "n1", codeIdentity: "/after", host: "after.example", outcome: .allowed)])
        let h = await (try openStore(dir)).history
        #expect(h.connections(scope: .all).map(\.connectionID) == ["n1"])
        #expect(h.destinations(scope: .all).map(\.host) == ["after.example"])
    }
}
