import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The helper path `via` through the journal and the snapshot.
extension PersistentTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("persistent journal replay keeps via and app counters")
    func persistentJournalReplayKeepsViaAndAppCounters() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let r = try await s1.ingest([
            viaOpen(t0, "c1", user: 501), viaOpen(t0, "c2", user: 0), viaOpen(t0, "c3", user: 501, via: nil),
            .data(at: t0 + 1, connectionID: "c1", bytesIn: 40, bytesOut: 2, userID: 501)
        ])
        #expect(r.accepted == 4)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)  // journal replay only
        let h = await s2.history
        #expect(h.encodeSnapshot() == expected)
        let rows501 = h.connections(scope: .user(501))
        #expect(rows501.first { $0.connectionID == "c1" }?.via == viaHelper)
        #expect(rows501.first { $0.connectionID == "c3" }?.via == nil)
        #expect(h.connections(scope: .user(0)).first?.via == viaHelper)
        #expect(h.topProcesses(windowSeconds: nil, scope: .user(501)).first?.name == viaApp, "counters stay keyed by the app, not the helper")
        #expect(h.topProcesses(windowSeconds: nil).first { $0.name == viaHelper } == nil)
        try await s2.compact()
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)  // snapshot
        let h3 = await s3.history
        #expect(h3.connections(scope: .user(501)).first { $0.connectionID == "c1" }?.via == viaHelper)
    }
}
