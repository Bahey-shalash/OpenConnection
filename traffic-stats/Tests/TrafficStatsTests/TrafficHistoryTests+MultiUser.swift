import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

private let t0: Int64 = 1_800_000_000

/// Two users in one history: queries by scope, partitions, the shared clock and the multi-user snapshot.
extension TrafficHistoryTests {
    /// Two users with the same connection ID, process and host, different volumes.
    func twoUsers() throws -> TrafficHistory {
        var h = try make(salt: 9)
        #expect(h.apply(.event(userOpen(t0, "c1", user: 501))) == nil)
        #expect(h.apply(.event(userOpen(t0, "c1", user: 502))) == nil)  // same ID, other user: not a duplicate
        #expect(h.apply(.event(userData(t0 + 1, "c1", user: 501, 1000, 10))) == nil)
        #expect(h.apply(.event(userData(t0 + 1, "c1", user: 502, 40, 4))) == nil)
        #expect(h.apply(.event(userOpen(t0 + 2, "c2", user: 502, proc: "app.B", host: "www.bbc.co.uk", rule: "r2"))) == nil)
        #expect(h.apply(.event(userData(t0 + 2, "c2", user: 502, 500))) == nil)
        return h
    }

    @Test("queries are restricted to one user or cover all")
    func queriesAreRestrictedToOneUserOrCoverAll() throws {
        let h = try twoUsers()
        #expect(h.users == [501, 502])
        #expect(h.counters(.all, scope: .user(501)).bytesIn == 1000)
        #expect(h.counters(.all, scope: .user(502)).bytesIn == 540)
        #expect(h.counters(.all, scope: .all).bytesIn == 1540)
        #expect(h.counters(.all).bytesIn == 1540, "default scope is all users")
        #expect(h.counters(.all, scope: .user(999)) == Counters(), "unknown user sees nothing")
        // Per-name counters never leak across users.
        #expect(h.counters(.domain, name: "bbc.co.uk", scope: .user(501)) == Counters())
        #expect(h.counters(.domain, name: "bbc.co.uk", scope: .user(502)).bytesIn == 500)
        #expect(h.counters(.process, name: "app.B", scope: .user(501)) == Counters())
        #expect(h.counters(.rule, name: "r2", scope: .user(501)) == Counters())
        #expect(h.counters(.process, name: "app.A", scope: .all).bytesIn == 1040, "same process name sums for an administrator")
    }

    @Test("top lists merge by name for all users and stay separate per user")
    func topListsMergeByNameForAllUsersAndStaySeparatePerUser() throws {
        let h = try twoUsers()
        let u501 = h.topProcesses(windowSeconds: nil, scope: .user(501))
        #expect(u501.map(\.name) == ["app.A"])
        #expect(u501[0].counters.bytesIn == 1000)
        let u502 = h.topProcesses(windowSeconds: nil, scope: .user(502))
        #expect(Set(u502.map(\.name)) == ["app.A", "app.B"])
        let all = h.topProcesses(windowSeconds: nil, scope: .all)
        #expect(all.map(\.name) == ["app.A", "app.B"])
        #expect(all[0].counters.bytesIn == 1040)
        #expect(all[0].counters.connections == 2)
        #expect(h.topDomains(windowSeconds: 3600, scope: .all).map(\.name) == ["example.com", "bbc.co.uk"])
        #expect(h.topDomains(windowSeconds: 3600, limit: 1, scope: .all).count == 1)
        #expect(h.topRules(windowSeconds: nil, scope: .user(501)).map(\.name) == ["r1"])
        #expect(h.topHosts(windowSeconds: nil, scope: .user(999)).count == 0)
    }

    @Test("a top list counts a user's connections that moved nothing when another user's bytes put the name on it")
    func aTopListCountsAUsersConnectionsWithoutBytes() throws {
        var h = try twoUsers()
        #expect(h.apply(.event(userOpen(t0 + 3, "c3", user: 503, proc: "app.A", rule: "r1"))) == nil)
        let all = h.topProcesses(windowSeconds: nil, scope: .all)
        #expect(all.map(\.name) == ["app.A", "app.B"])
        #expect(all.first?.counters.connections == 3)
        #expect(h.topProcesses(windowSeconds: 3600, scope: .all).first?.counters.connections == 3)
        #expect(h.topProcesses(windowSeconds: nil, scope: .user(503)).isEmpty, "a name without bytes is still not listed")
    }

    @Test("time series merges and filters by user")
    func timeSeriesMergesAndFiltersByUser() throws {
        let h = try twoUsers()
        let a = h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .user(501))
        #expect(a.map(\.counters.bytesIn) == [0, 1000, 0, 0])
        let all = h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .all)
        #expect(all.map(\.counters.bytesIn) == [0, 1040, 500, 0])
        #expect(all.map(\.start) == [t0, t0 + 1, t0 + 2, t0 + 3])
        #expect(h.timeSeries(.all, from: t0, to: t0 + 3, step: 1, scope: .user(7)).isEmpty)
    }

    @Test("connection table carries user ID and paginates across users")
    func connectionTableCarriesUserIDAndPaginatesAcrossUsers() throws {
        let h = try twoUsers()
        let one = h.connections(scope: .user(501))
        #expect(one.map(\.connectionID) == ["c1"])
        #expect(one[0].userID == 501)
        let all = h.connections(sort: .firstSeenAscending, scope: .all)
        #expect(all.count == 3)
        #expect(Set(all.map { "\($0.userID)/\($0.connectionID)" }) == ["501/c1", "502/c1", "502/c2"])
        #expect(all.last?.connectionID == "c2")
        let byBytes = h.connections(sort: .totalBytesDescending, scope: .all)
        #expect(byBytes.map { $0.bytesIn } == [1000, 500, 40])
        let page = h.connections(sort: .totalBytesDescending, limit: 1, offset: 1, scope: .all)
        #expect(page.map { $0.bytesIn } == [500])
        #expect(h.connectionCount == 3)
        #expect(h.connectionCount(scope: .user(501)) == 1)
        #expect(h.connections(limit: 0).isEmpty)
        #expect(h.connections(offset: -1).isEmpty)
        #expect(h.connections(limit: Int.max, offset: Int.max).isEmpty)
    }

    @Test("legacy calls without user behave as user zero")
    func legacyCallsWithoutUserBehaveAsUserZero() throws {
        var h = try make(salt: 9)
        h.apply(.event(.open(at: t0, connectionID: "old", codeIdentity: "app", host: "x.example.com", outcome: .denied)))
        h.apply(.event(.data(at: t0, connectionID: "old", bytesIn: 5, bytesOut: 6)))
        #expect(h.users == [0])
        #expect(h.counters(.all, scope: .user(0)).totalBytes == 11)
        #expect(h.connections()[0].userID == 0)
    }

    @Test("rule usage is per user and merged for an administrator")
    func ruleUsageIsPerUserAndMergedForAdministrator() throws {
        var h = try twoUsers()
        #expect(h.recordRuleMatch(ruleID: "r1", at: t0 + 3, userID: 501) == nil)
        #expect(h.ruleUsage("r1", scope: .user(501))?.matchCount == 2)
        #expect(h.ruleUsage("r1", scope: .user(502))?.matchCount == 1)
        #expect(h.ruleUsage("r1", scope: .all)?.matchCount == 3)
        #expect(h.ruleUsage("r1", scope: .all)?.lastMatch == t0 + 3)
        #expect(h.ruleUsage("r2", scope: .user(501)) == nil)
        #expect(h.allRuleUsage(scope: .user(502)).keys.sorted() == ["r1", "r2"])
        #expect(h.allRuleUsage(scope: .all)["r1"]?.matchCount == 3)
        h.forgetRules(["r1"], userID: 501)
        #expect(h.ruleUsage("r1", scope: .user(501)) == nil)
        #expect(h.ruleUsage("r1", scope: .user(502))?.matchCount == 1)
    }

    @Test("a hide is scoped to the partition of the user")
    func hideIsScopedToThePartitionOfTheUser() throws {
        var h = try twoUsers()
        #expect(h.hide(connectionIDs: ["c1"], userID: 501) == 1)
        #expect(h.counters(.hidden, scope: .user(501)).bytesIn == 1000)
        #expect(h.counters(.hidden, scope: .user(502)) == Counters(), "other user's traffic is untouched")
        #expect(h.connections(scope: .user(502)).count == 2)
        #expect(h.counters(.process, name: "app.A", scope: .user(502)).bytesIn == 40)
        // An administrator-wide hide by ID reaches every partition that has the ID.
        #expect(h.hide(connectionIDs: ["c1"]) == 1)
        #expect(h.counters(.hidden, scope: .all).bytesIn == 1040)
        // Later events of a hidden connection stay anonymous and stay inside their own user.
        h.apply(.event(userData(t0 + 5, "c1", user: 501, 7)))
        #expect(h.counters(.hidden, scope: .user(501)).bytesIn == 1007)
        #expect(h.counters(.hidden, scope: .user(502)).bytesIn == 40)
        #expect(h.hide(matching: ConnectionFilter(), userID: 502) == 1)
        #expect(h.connectionCount == 0)
    }

    @Test("a query and a hide cover a set of users, each counted once")
    func aSetOfUsers() throws {
        var h = try twoUsers()
        #expect(h.apply(.event(userOpen(t0 + 3, "c1", user: 503))) == nil)
        let both = UserScope.users([501, 502, 999])
        #expect(h.counters(.all, scope: both).bytesIn == 1540)
        #expect(h.connections(scope: both).map(\.userID).sorted() == [501, 502, 502])
        #expect(h.topProcesses(windowSeconds: nil, scope: both).first?.counters.connections == 2)
        #expect(h.counters(.all, scope: .users([501])) == h.counters(.all, scope: .user(501)))
        #expect(h.hide(connectionIDs: ["c1"], scope: both) == 2)
        #expect(h.connections(scope: .all).map(\.userID).sorted() == [502, 503])
    }

    @Test("a hidden identity leaves no trace for other users either")
    func hiddenIdentityLeavesNoTraceForOtherUsersEither() throws {
        var h = try twoUsers()
        h.hide(connectionIDs: ["c2"], userID: 502)
        #expect(h.counters(.domain, name: "bbc.co.uk", scope: .all) == Counters())
        #expect(!h.encodeSnapshot().isEmpty)
        #expect(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "bbc.co.uk") == nil)
        #expect(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "www.bbc") == nil)
    }

    @Test("the clock is shared, so a quiet user's data still ages out")
    func clockIsSharedSoAQuietUsersDataStillAgesOut() throws {
        var h = try make(salt: 9)
        h.apply(.event(userOpen(t0, "q", user: 1)))
        h.apply(.event(userData(t0, "q", user: 1, 100)))
        // User 2 moves time forward by four days; user 1's 1-second bucket must roll up and then expire like any other.
        h.apply(.event(userOpen(t0 + 4 * 86_400, "z", user: 2)))
        #expect(h.now == t0 + 4 * 86_400)
        #expect(h.bucketCountsPerTier[0] == 1, "only user 2's fresh bucket is left in the finest tier")
        #expect(h.counters(.all, scope: .user(1)).bytesIn == 100, "all-time totals survive")
        #expect(h.counters(.all, windowSeconds: 3600, scope: .user(1)).bytesIn == 0)
    }

    @Test("rejected first event does not create a partition and user limit holds")
    func rejectedFirstEventDoesNotCreateAPartitionAndUserLimitHolds() throws {
        var cfg = HistoryConfiguration()
        cfg.maxUsers = 2
        var h = try make(cfg, salt: 9)
        #expect(h.apply(.event(.data(at: t0, connectionID: "nope", bytesIn: 1, bytesOut: 1, userID: 9))) == .unknownConnection)
        #expect(h.apply(.event(.open(at: -5, connectionID: "bad", codeIdentity: "a", outcome: .allowed, userID: 8))) == .invalid)
        #expect(h.users.isEmpty)
        #expect(h.apply(.event(userOpen(t0, "a", user: 1))) == nil)
        #expect(h.apply(.event(userOpen(t0, "a", user: 2))) == nil)
        #expect(h.apply(.event(userOpen(t0, "a", user: 3))) == .capacity)
        #expect(h.users == [1, 2])
        #expect(h.apply(.event(userData(t0, "a", user: 1, 5))) == nil, "existing users are not affected by the limit")
        var bad = HistoryConfiguration()
        bad.maxUsers = 0
        #expect(throws: (any Error).self) { try TrafficHistory(configuration: bad) }
    }

    @Test("snapshot round trip keeps every user and is deterministic")
    func snapshotRoundTripKeepsEveryUserAndIsDeterministic() throws {
        let h = try twoUsers()
        let enc = h.encodeSnapshot()
        let back = try TrafficHistory.decodeSnapshot(enc, configuration: HistoryConfiguration())
        #expect(back.encodeSnapshot() == enc)
        #expect(back.users == [501, 502])
        #expect(back.counters(.all, scope: .user(502)).bytesIn == 540)
        #expect(back.now == h.now)
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 60)) {
            #expect(throws: (any Error).self, "cut at \(cut)") { try TrafficHistory.decodeSnapshot(Array(enc[..<cut]), configuration: HistoryConfiguration()) }
        }
        var dup = Array(enc)
        dup[0] = 7
        #expect(throws: TrafficStatsError.unsupportedVersion) { try TrafficHistory.decodeSnapshot(dup, configuration: HistoryConfiguration()) }
    }

    @Test("single user snapshot from before this change still loads as user zero")
    func singleUserSnapshotFromBeforeThisChangeStillLoadsAsUserZero() throws {
        var legacy = try UserTrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 1, count: 16))
        legacy.apply(.event(.open(at: t0, connectionID: "L", codeIdentity: "old.app", host: "h.example.org", outcome: .allowed)))
        legacy.apply(.event(.data(at: t0 + 1, connectionID: "L", bytesIn: 77, bytesOut: 0)))
        let bytes = legacy.encodeSnapshot()
        #expect(bytes[0] == 1)
        let h = try TrafficHistory.decodeSnapshot(bytes, configuration: HistoryConfiguration())
        #expect(h.users == [0])
        #expect(h.counters(.all, scope: .user(0)).bytesIn == 77)
        #expect(h.encodeSnapshot()[0] == 2, "re-saved in the multi-user format")
    }
}
