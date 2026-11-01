import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Owner report from the VM (see `TrafficHistoryTests+RepeatConnections`): new connections keep arriving across snapshot, journal and reopen.
extension PersistentTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("new connections keep arriving through a snapshot journal and reopen")
    func newConnectionsKeepArrivingThroughASnapshotJournalAndReopen() async throws {
        let dir = try scratch.storeDirectory()
        let clock: @Sendable () -> Int64 = { 1_800_100_000 }
        var next = 0
        for round in 0..<3 {
            let store = try PersistentTrafficHistory(
                directory: dir, key: TrafficStoreFixture.key, durable: false, generationProtection: .none, clock: clock)
            for _ in 0..<40 {
                let report = try await store.ingest([repeatOpen(next, address: "10.211.55.\(next % 250)", at: t0 + Int64(next))])
                #expect(report.accepted == 1, "connection \(next) of round \(round)")
                next += 1
            }
            if round == 1 { try await store.compact() }
            let listed = await store.history.connectionCount(scope: .user(501))
            #expect(listed == next)
        }
    }
}
