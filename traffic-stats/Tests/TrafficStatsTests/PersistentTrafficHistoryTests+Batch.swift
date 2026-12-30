import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// One journal record per provider report batch (history-store-design.md, sections 3 and 5).
extension PersistentTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("a batch is one journal record and refuses the future")
    func aBatchIsOneJournalRecordAndRefusesTheFuture() async throws {
        let dir = try scratch.storeDirectory()
        let clock: @Sendable () -> Int64 = { 1_800_000_100 }
        let store = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: clock)
        try await store.ingest([.open(at: t0, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", outcome: .allowed, userID: 501)])
        let before = await store.generation
        let state = ReportState(disposition: .allowed, sequence: 3, reportedAt: t0 + 10)
        let outcome = try await store.record([
            .event(.data(at: t0 + 10, connectionID: "c", bytesIn: 40, bytesOut: 4, userID: 501)), .event(.close(at: t0 + 10, connectionID: "c", userID: 501)),
            .report(connectionID: "c", state: state, userID: 501), .event(.data(at: t0 + 10_000, connectionID: "c", bytesIn: 1, bytesOut: 1, userID: 501))
        ])
        #expect(outcome == [nil, nil, nil, .timeOutOfRange])
        let after = await store.generation
        #expect(after == before + 1, "one record for the whole batch")
        let reopened = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: clock)
        let rows = await reopened.history.connections(scope: .user(501))
        let row = try #require(rows.first)
        #expect(row.report == state)
        #expect(row.closedAt == t0 + 10)
        #expect(row.bytesIn == 40, "the refused event was not journaled")
    }

    /// Pins R-31: every deleted rule rewrote the whole history once.
    @Test("forgetting many rules rewrites the files once, and the copy from before is refused")
    func forgettingManyRulesIsOneRewrite() async throws {
        let dir = try scratch.storeDirectory()
        let store = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock)
        let ids = (0..<200).map { "r\($0)" }
        try await store.record((ids + ["kept"]).map { .ruleMatch(ruleID: $0, at: t0) })
        let names = ["traffic.snapshot", "traffic.log"]
        let old = try names.map { try Data(contentsOf: dir.appendingPathComponent($0)) }
        let before = await store.generation
        try await store.forgetRules(ids)
        #expect(await store.generation == before + 1)
        #expect(await store.journalBytes == 8, "the journal names a deleted rule")
        try await store.forgetRules(ids + ["never seen"])
        #expect(await store.generation == before + 1, "nothing to forget, nothing to write")
        let reopened = try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock)
        #expect(await Array(reopened.history.allRuleUsage().keys) == ["kept"])
        for (name, data) in zip(names, old) { try data.write(to: dir.appendingPathComponent(name)) }
        #expect(throws: TrafficStatsError.self) {
            try PersistentTrafficHistory(directory: dir, key: TrafficStoreFixture.key, durable: false, clock: TrafficStoreFixture.clock)
        }
    }

    @Test("rules whose forgetting could not be written are written by the next compaction")
    func aFailedForgettingIsStillOwed() async throws {
        let dir = URL(fileURLWithPath: "/store")
        let store = try PersistentTrafficHistory(
            directory: dir, key: TrafficStoreFixture.key, configuration: HistoryConfiguration(), durable: false, compactionThresholdBytes: 4096,
            generationProtection: .directoryFile, allowRollback: false, clock: TrafficStoreFixture.clock, fileSystem: files, journals: journals)
        try await store.recordRuleMatch(ruleID: "r", at: t0)
        files.failNext(.replace)
        await #expect(throws: (any Error).self) { try await store.forgetRules(["r"]) }
        #expect(await store.hasUnwrittenChanges)
        try await store.compact()
        #expect(await !store.hasUnwrittenChanges)
    }
}
