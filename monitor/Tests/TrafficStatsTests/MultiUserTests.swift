import XCTest
import CryptoKit
@testable import TrafficStats

private let t0: Int64 = 1_800_000_000
private func open(_ at: Int64, _ id: String, user: UInt32, proc: String = "app.A", host: String? = "cdn.example.com", rule: String? = "r1") -> TrafficEvent {
    .open(
        at: at, connectionID: id, codeIdentity: proc, host: host, remoteAddress: "203.0.113.5", remotePort: 443, ruleID: rule, outcome: .allowed, userID: user)
}
private func data(_ at: Int64, _ id: String, user: UInt32, _ i: UInt64, _ o: UInt64 = 0) -> TrafficEvent {
    .data(at: at, connectionID: id, bytesIn: i, bytesOut: o, userID: user)
}
private let fixedClock: @Sendable () -> Int64 = { 1_900_000_000 }

final class MultiUserTests: XCTestCase {
    func make(_ cfg: HistoryConfiguration = HistoryConfiguration()) throws -> TrafficHistory {
        try TrafficHistory(configuration: cfg, salt: Array(repeating: 9, count: 16))
    }
    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("octusers-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }

    /// Two users with the same connection ID, process and host, different volumes.
    func twoUsers() throws -> TrafficHistory {
        var h = try make()
        XCTAssertNil(h.apply(.event(open(t0, "c1", user: 501))))
        XCTAssertNil(h.apply(.event(open(t0, "c1", user: 502))))  // same ID, other user: not a duplicate
        XCTAssertNil(h.apply(.event(data(t0 + 1, "c1", user: 501, 1000, 10))))
        XCTAssertNil(h.apply(.event(data(t0 + 1, "c1", user: 502, 40, 4))))
        XCTAssertNil(h.apply(.event(open(t0 + 2, "c2", user: 502, proc: "app.B", host: "www.bbc.co.uk", rule: "r2"))))
        XCTAssertNil(h.apply(.event(data(t0 + 2, "c2", user: 502, 500))))
        return h
    }

    // MARK: separation

    func testQueriesAreRestrictedToOneUserOrCoverAll() throws {
        let h = try twoUsers()
        XCTAssertEqual(h.users, [501, 502])
        XCTAssertEqual(h.counters(.all, scope: .user(501)).bytesIn, 1000)
        XCTAssertEqual(h.counters(.all, scope: .user(502)).bytesIn, 540)
        XCTAssertEqual(h.counters(.all, scope: .all).bytesIn, 1540)
        XCTAssertEqual(h.counters(.all).bytesIn, 1540, "default scope is all users")
        XCTAssertEqual(h.counters(.all, scope: .user(999)), Counters(), "unknown user sees nothing")
        // Per-name counters never leak across users.
        XCTAssertEqual(h.counters(.domain, name: "bbc.co.uk", scope: .user(501)), Counters())
        XCTAssertEqual(h.counters(.domain, name: "bbc.co.uk", scope: .user(502)).bytesIn, 500)
        XCTAssertEqual(h.counters(.process, name: "app.B", scope: .user(501)), Counters())
        XCTAssertEqual(h.counters(.rule, name: "r2", scope: .user(501)), Counters())
        XCTAssertEqual(h.counters(.process, name: "app.A", scope: .all).bytesIn, 1040, "same process name sums for an administrator")
    }

    func testTopListsMergeByNameForAllUsersAndStaySeparatePerUser() throws {
        let h = try twoUsers()
        let u501 = h.topProcesses(windowSeconds: nil, scope: .user(501))
        XCTAssertEqual(u501.map(\.name), ["app.A"])
        XCTAssertEqual(u501[0].counters.bytesIn, 1000)
        let u502 = h.topProcesses(windowSeconds: nil, scope: .user(502))
        XCTAssertEqual(Set(u502.map(\.name)), ["app.A", "app.B"])
        let all = h.topProcesses(windowSeconds: nil, scope: .all)
        XCTAssertEqual(all.map(\.name), ["app.A", "app.B"])
        XCTAssertEqual(all[0].counters.bytesIn, 1040)
        XCTAssertEqual(all[0].counters.connections, 2)
        XCTAssertEqual(h.topDomains(windowSeconds: 3600, scope: .all).map(\.name), ["example.com", "bbc.co.uk"])
        XCTAssertEqual(h.topDomains(windowSeconds: 3600, limit: 1, scope: .all).count, 1)
        XCTAssertEqual(h.topRules(windowSeconds: nil, scope: .user(501)).map(\.name), ["r1"])
        XCTAssertEqual(h.topHosts(windowSeconds: nil, scope: .user(999)).count, 0)
    }

    func testTimeSeriesMergesAndFiltersByUser() throws {
        let h = try twoUsers()
        let a = h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .user(501))
        XCTAssertEqual(a.map(\.counters.bytesIn), [0, 1000, 0, 0])
        let all = h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .all)
        XCTAssertEqual(all.map(\.counters.bytesIn), [0, 1040, 500, 0])
        XCTAssertEqual(all.map(\.start), [t0, t0 + 1, t0 + 2, t0 + 3])
        XCTAssertTrue(h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .user(7)).isEmpty)
    }

    func testConnectionTableCarriesUserIDAndPaginatesAcrossUsers() throws {
        let h = try twoUsers()
        let one = h.connections(scope: .user(501))
        XCTAssertEqual(one.map(\.connectionID), ["c1"])
        XCTAssertEqual(one[0].userID, 501)
        let all = h.connections(sort: .firstSeenAscending, scope: .all)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(Set(all.map { "\($0.userID)/\($0.connectionID)" }), ["501/c1", "502/c1", "502/c2"])
        XCTAssertEqual(all.last?.connectionID, "c2")
        let byBytes = h.connections(sort: .totalBytesDescending, scope: .all)
        XCTAssertEqual(byBytes.map { $0.bytesIn }, [1000, 500, 40])
        let page = h.connections(sort: .totalBytesDescending, limit: 1, offset: 1, scope: .all)
        XCTAssertEqual(page.map { $0.bytesIn }, [500])
        XCTAssertEqual(h.connectionCount, 3)
        XCTAssertEqual(h.connectionCount(scope: .user(501)), 1)
        XCTAssertTrue(h.connections(limit: 0).isEmpty)
        XCTAssertTrue(h.connections(offset: -1).isEmpty)
        XCTAssertTrue(h.connections(limit: Int.max, offset: Int.max).isEmpty)
    }

    func testLegacyCallsWithoutUserBehaveAsUserZero() throws {
        var h = try make()
        h.apply(.event(.open(at: t0, connectionID: "old", codeIdentity: "app", host: "x.example.com", outcome: .denied)))
        h.apply(.event(.data(at: t0, connectionID: "old", bytesIn: 5, bytesOut: 6)))
        XCTAssertEqual(h.users, [0])
        XCTAssertEqual(h.counters(.all, scope: .user(0)).totalBytes, 11)
        XCTAssertEqual(h.connections()[0].userID, 0)
    }

    func testRuleUsageIsPerUserAndMergedForAdmin() throws {
        var h = try twoUsers()
        XCTAssertNil(h.recordRuleMatch(ruleID: "r1", at: t0 + 3, userID: 501))
        XCTAssertEqual(h.ruleUsage("r1", scope: .user(501))?.matchCount, 2)
        XCTAssertEqual(h.ruleUsage("r1", scope: .user(502))?.matchCount, 1)
        XCTAssertEqual(h.ruleUsage("r1", scope: .all)?.matchCount, 3)
        XCTAssertEqual(h.ruleUsage("r1", scope: .all)?.lastMatch, t0 + 3)
        XCTAssertNil(h.ruleUsage("r2", scope: .user(501)))
        XCTAssertEqual(h.allRuleUsage(scope: .user(502)).keys.sorted(), ["r1", "r2"])
        XCTAssertEqual(h.allRuleUsage(scope: .all)["r1"]?.matchCount, 3)
        h.forgetRule("r1", userID: 501)
        XCTAssertNil(h.ruleUsage("r1", scope: .user(501)))
        XCTAssertEqual(h.ruleUsage("r1", scope: .user(502))?.matchCount, 1)
    }

    func testHideIsScopedToTheUsersPartition() throws {
        var h = try twoUsers()
        XCTAssertEqual(h.hide(connectionIDs: ["c1"], userID: 501), 1)
        XCTAssertEqual(h.counters(.hidden, scope: .user(501)).bytesIn, 1000)
        XCTAssertEqual(h.counters(.hidden, scope: .user(502)), Counters(), "other user's traffic is untouched")
        XCTAssertEqual(h.connections(scope: .user(502)).count, 2)
        XCTAssertEqual(h.counters(.process, name: "app.A", scope: .user(502)).bytesIn, 40)
        // An administrator-wide hide by ID reaches every partition that has the ID.
        XCTAssertEqual(h.hide(connectionIDs: ["c1"]), 1)
        XCTAssertEqual(h.counters(.hidden, scope: .all).bytesIn, 1040)
        // Later events of a hidden connection stay anonymous and stay inside their own user.
        h.apply(.event(data(t0 + 5, "c1", user: 501, 7)))
        XCTAssertEqual(h.counters(.hidden, scope: .user(501)).bytesIn, 1007)
        XCTAssertEqual(h.counters(.hidden, scope: .user(502)).bytesIn, 40)
        XCTAssertEqual(h.hide(matching: ConnectionFilter(), userID: 502), 1)
        XCTAssertEqual(h.connectionCount, 0)
    }

    func testHiddenIdentityLeavesNoTraceForOtherUsersEither() throws {
        var h = try twoUsers()
        h.hide(connectionIDs: ["c2"], userID: 502)
        XCTAssertEqual(h.counters(.domain, name: "bbc.co.uk", scope: .all), Counters())
        XCTAssertFalse(h.encodeSnapshot().isEmpty)
        XCTAssertNil(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "bbc.co.uk"))
        XCTAssertNil(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "www.bbc"))
    }

    func testClockIsSharedSoAQuietUsersDataStillAgesOut() throws {
        var h = try make()
        h.apply(.event(open(t0, "q", user: 1)))
        h.apply(.event(data(t0, "q", user: 1, 100)))
        // User 2 moves time forward by four days; user 1's 1-second bucket must roll up and then expire like any other.
        h.apply(.event(open(t0 + 4 * 86_400, "z", user: 2)))
        XCTAssertEqual(h.now, t0 + 4 * 86_400)
        XCTAssertEqual(h.bucketCountsPerTier[0], 1, "only user 2's fresh bucket is left in the finest tier")
        XCTAssertEqual(h.counters(.all, scope: .user(1)).bytesIn, 100, "all-time totals survive")
        XCTAssertEqual(h.counters(.all, windowSeconds: 3600, scope: .user(1)).bytesIn, 0)
    }

    func testRejectedFirstEventDoesNotCreateAPartitionAndUserLimitHolds() throws {
        var cfg = HistoryConfiguration()
        cfg.maxUsers = 2
        var h = try make(cfg)
        XCTAssertEqual(h.apply(.event(.data(at: t0, connectionID: "nope", bytesIn: 1, bytesOut: 1, userID: 9))), .unknownConnection)
        XCTAssertEqual(h.apply(.event(.open(at: -5, connectionID: "bad", codeIdentity: "a", outcome: .allowed, userID: 8))), .invalid)
        XCTAssertTrue(h.users.isEmpty)
        XCTAssertNil(h.apply(.event(open(t0, "a", user: 1))))
        XCTAssertNil(h.apply(.event(open(t0, "a", user: 2))))
        XCTAssertEqual(h.apply(.event(open(t0, "a", user: 3))), .capacity)
        XCTAssertEqual(h.users, [1, 2])
        XCTAssertNil(h.apply(.event(data(t0, "a", user: 1, 5))), "existing users are not affected by the limit")
        var bad = HistoryConfiguration()
        bad.maxUsers = 0
        XCTAssertThrowsError(try TrafficHistory(configuration: bad))
    }

    // MARK: encoding and persistence

    func testSnapshotRoundTripKeepsEveryUserAndIsDeterministic() throws {
        let h = try twoUsers()
        let enc = h.encodeSnapshot()
        let back = try TrafficHistory.decodeSnapshot(enc, configuration: HistoryConfiguration())
        XCTAssertEqual(back.encodeSnapshot(), enc)
        XCTAssertEqual(back.users, [501, 502])
        XCTAssertEqual(back.counters(.all, scope: .user(502)).bytesIn, 540)
        XCTAssertEqual(back.now, h.now)
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 60)) {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(Array(enc[..<cut]), configuration: HistoryConfiguration()), "cut at \(cut)")
        }
        var dup = Array(enc)
        dup[0] = 7
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(dup, configuration: HistoryConfiguration())) {
            XCTAssertEqual($0 as? TrafficStatsError, .unsupportedVersion)
        }
    }

    func testSingleUserSnapshotFromBeforeThisChangeStillLoadsAsUserZero() throws {
        var legacy = try UserTrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 1, count: 16))
        legacy.apply(.event(.open(at: t0, connectionID: "L", codeIdentity: "old.app", host: "h.example.org", outcome: .allowed)))
        legacy.apply(.event(.data(at: t0 + 1, connectionID: "L", bytesIn: 77, bytesOut: 0)))
        let bytes = legacy.encodeSnapshot()
        XCTAssertEqual(bytes[0], 1)
        let h = try TrafficHistory.decodeSnapshot(bytes, configuration: HistoryConfiguration())
        XCTAssertEqual(h.users, [0])
        XCTAssertEqual(h.counters(.all, scope: .user(0)).bytesIn, 77)
        XCTAssertEqual(h.encodeSnapshot()[0], 2, "re-saved in the multi-user format")
    }

    func testJournalEncodingKeepsUserlessRecordsOldFormat() throws {
        var w = ByteWriter()
        HistoryOperation.event(.close(at: t0, connectionID: "x")).encode(into: &w)
        XCTAssertEqual(w.bytes[0], 19, "user 0 keeps the original tag, so old journals and new readers agree")
        var w2 = ByteWriter()
        HistoryOperation.event(.close(at: t0, connectionID: "x", userID: 501)).encode(into: &w2)
        XCTAssertEqual(w2.bytes[0], 35)
        var r = ByteReader(w2.bytes)
        XCTAssertEqual(try HistoryOperation.decode(from: &r), .event(.close(at: t0, connectionID: "x", userID: 501)))
        var w3 = ByteWriter()
        HistoryOperation.ruleMatch(ruleID: "r", at: 5, userID: 7).encode(into: &w3)
        var r3 = ByteReader(w3.bytes)
        XCTAssertEqual(try HistoryOperation.decode(from: &r3), .ruleMatch(ruleID: "r", at: 5, userID: 7))
        // A user-tagged record claiming user 0 is not something we write, so it is refused.
        var forged = ByteReader([33, 0, 5, 0x78, 0])
        XCTAssertThrowsError(try HistoryOperation.decode(from: &forged))
    }

    func testPersistentStoreReplaysCompactsAndReopensWithManyUsers() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        var report = try await s1.ingest([
            open(t0, "c", user: 501), open(t0, "c", user: 502), data(t0 + 1, "c", user: 501, 10), data(t0 + 1, "c", user: 502, 99)
        ])
        XCTAssertEqual(report.accepted, 4)
        try await s1.recordRuleMatch(ruleID: "rx", at: t0 + 2, userID: 502)
        report = try await s1.ingest([data(t0 + 3, "c", user: 777, 1)])
        XCTAssertEqual(report.rejected[.unknownConnection], 1)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        let got = await s2.history.encodeSnapshot()
        XCTAssertEqual(got, expected, "journal replay recreates identical partitions, including salts")
        let h = await s2.history
        XCTAssertEqual(h.counters(.all, scope: .user(502)).bytesIn, 99)
        XCTAssertEqual(h.counters(.all, scope: .user(501)).bytesIn, 10)
        XCTAssertEqual(h.ruleUsage("rx", scope: .user(502))?.matchCount, 1)
        XCTAssertNil(h.ruleUsage("rx", scope: .user(501)))
        XCTAssertEqual(h.users, [501, 502], "the rejected event for user 777 created nothing")
        try await s2.compact()
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        let again = await s3.history.encodeSnapshot()
        XCTAssertEqual(again, expected)
        // hide with a user scope compacts and removes the details from the stored state.
        let hid = try await s3.hide(connectionIDs: ["c"], userID: 501)
        XCTAssertEqual(hid, 1)
        let s4 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        let h4 = await s4.history
        XCTAssertEqual(h4.connections(scope: .user(501)).count, 0)
        XCTAssertEqual(h4.connections(scope: .user(502)).count, 1)
        XCTAssertEqual(h4.counters(.hidden, scope: .user(501)).bytesIn, 10)
    }

    func testEncryptedFilesDoNotContainUserIDsOrNames() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        try await s.ingest([open(t0, "visible-id-123", user: 501, proc: "secret.process.name", host: "secret-host.example.com")])
        try await s.compact()
        for f in ["traffic.snapshot", "traffic.log"] {
            let d = try Data(contentsOf: dir.appendingPathComponent(f))
            XCTAssertNil(d.range(of: Data("secret".utf8)))
            XCTAssertNil(d.range(of: Data("visible-id".utf8)))
        }
    }
}
