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
}
