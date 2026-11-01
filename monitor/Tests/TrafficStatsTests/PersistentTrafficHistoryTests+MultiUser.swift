import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Many users in one persistent store: replay, compaction, a user-scoped hide, and nothing readable in the files.
extension PersistentTrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("persistent store replays compacts and reopens with many users")
    func persistentStoreReplaysCompactsAndReopensWithManyUsers() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        var report = try await s1.ingest([
            userOpen(t0, "c", user: 501), userOpen(t0, "c", user: 502), userData(t0 + 1, "c", user: 501, 10), userData(t0 + 1, "c", user: 502, 99)
        ])
        #expect(report.accepted == 4)
        try await s1.recordRuleMatch(ruleID: "rx", at: t0 + 2, userID: 502)
        report = try await s1.ingest([userData(t0 + 3, "c", user: 777, 1)])
        #expect(report.rejected[.unknownConnection] == 1)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let got = await s2.history.encodeSnapshot()
        #expect(got == expected, "journal replay recreates identical partitions, including salts")
        let h = await s2.history
        #expect(h.counters(.all, scope: .user(502)).bytesIn == 99)
        #expect(h.counters(.all, scope: .user(501)).bytesIn == 10)
        #expect(h.ruleUsage("rx", scope: .user(502))?.matchCount == 1)
        #expect(h.ruleUsage("rx", scope: .user(501)) == nil)
        #expect(h.users == [501, 502], "the rejected event for user 777 created nothing")
        try await s2.compact()
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let again = await s3.history.encodeSnapshot()
        #expect(again == expected)
        // hide with a user scope compacts and removes the details from the stored state.
        let hid = try await s3.hide(connectionIDs: ["c"], userID: 501)
        #expect(hid == 1)
        let s4 = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        let h4 = await s4.history
        #expect(h4.connections(scope: .user(501)).count == 0)
        #expect(h4.connections(scope: .user(502)).count == 1)
        #expect(h4.counters(.hidden, scope: .user(501)).bytesIn == 10)
    }

    @Test("encrypted files do not contain user IDs or names")
    func encryptedFilesDoNotContainUserIDsOrNames() async throws {
        let dir = try scratch.storeDirectory()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: TrafficStoreFixture.clock)
        try await s.ingest([userOpen(t0, "visible-id-123", user: 501, proc: "secret.process.name", host: "secret-host.example.com")])
        try await s.compact()
        for f in ["traffic.snapshot", "traffic.log"] {
            let d = try Data(contentsOf: dir.appendingPathComponent(f))
            #expect(d.range(of: Data("secret".utf8)) == nil)
            #expect(d.range(of: Data("visible-id".utf8)) == nil)
        }
    }
}
