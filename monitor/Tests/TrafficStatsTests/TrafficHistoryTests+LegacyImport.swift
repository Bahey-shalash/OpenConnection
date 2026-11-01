import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// Import rules 1 to 3 of history-store-design.md, section 4, on the store's value, with the archive `history-rich.enc` the retired
/// store wrote (key 32 bytes of 0x01).
extension TrafficHistoryTests {
    private var origin: Int64 { 1_800_000_000 }

    private var alpha: String { "/Applications/Alpha.app/Contents/MacOS/Alpha" }

    private func rich() throws -> LegacyConnectionHistoryArchive {
        try LegacyConnectionHistoryArchive(
            archive: try GoldenFile.read("ConnectionHistory", "history-rich.enc"), key: SymmetricKey(data: Data(repeating: 1, count: 32)))
    }

    private func open(_ id: String, user: UInt32, at offset: Int64, host: String) -> HistoryOperation {
        .event(.open(at: origin + offset, connectionID: id, codeIdentity: alpha, host: host, remoteAddress: "203.0.113.1", outcome: .allowed, userID: user))
    }

    @Test("a flow only the archive has is added with its bytes detail and report")
    func aFlowOnlyTheArchiveHasIsAddedWithItsBytesDetailAndReport() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        let report = h.importLegacy(try rich())
        #expect(report == LegacyImportReport(completed: 0, added: 4, refused: 0, hidden: 0))
        let rows = Dictionary(uniqueKeysWithValues: h.connections(limit: 100).map { ($0.connectionID, $0) })
        let closed = try #require(rows["closed"])
        #expect(closed.userID == 501)
        #expect(closed.codeIdentity == alpha)
        #expect(closed.host == "alias.closed.example.org", "the first verified name, as the service records it")
        #expect(closed.ruleID == "rule-501")
        #expect(closed.outcome == .allowed)
        #expect(closed.firstSeen == origin)
        #expect(closed.closedAt == origin + 70)
        #expect(closed.bytesIn == 900)
        #expect(closed.bytesOut == 30)
        #expect(closed.detail?.verifiedHostnames == ["closed.example.org", "alias.closed.example.org"])
        #expect(closed.report == ReportState(disposition: .allowed, sequence: 2, reportedAt: origin + 70))
        #expect(rows["idle"]?.closedAt == nil, "an open flow stays open")
        #expect(rows["blocked"]?.outcome == .denied)
        // The buckets, the totals and the ledger agree with the rows.
        #expect(h.counters(.all, scope: .user(501)) == Counters(bytesIn: 902, bytesOut: 31, connections: 3, allowed: 2, denied: 1))
        #expect(h.counters(.all, windowSeconds: 86_400, now: origin + 3_800, scope: .user(501)).bytesIn == 902)
        #expect(h.ledger(of: "closed", userID: 501)?.reduce(0) { $0 + $1.counters.bytesIn } == 900)
        #expect(h.counters(.process, name: "/usr/local/bin/beta", scope: .user(502)).bytesOut == 7)
    }

    @Test("a row this store has gets detail and report but no counters")
    func aRowThisStoreHasGetsDetailAndReportButNoCounters() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(h.apply(open("closed", user: 501, at: 1, host: "closed.example.org")) == nil)
        #expect(h.apply(.event(.data(at: origin + 2, connectionID: "closed", bytesIn: 900, bytesOut: 30, userID: 501))) == nil)
        let counted = h.counters(.all, scope: .user(501))
        let report = h.importLegacy(try rich())
        #expect(report.completed == 1)
        #expect(report.added == 3)
        let row = try #require(h.connections(limit: 100).first { $0.connectionID == "closed" })
        #expect(row.detail?.processInstanceID == "audit-token:501-closed")
        #expect(row.report?.sequence == 2)
        #expect(row.closedAt == nil, "the row's own state is not rewritten")
        #expect(row.bytesIn == 900)
        var withoutAdded = h.counters(.all, scope: .user(501))
        withoutAdded.subtract(Counters(bytesIn: 2, bytesOut: 1, connections: 2, allowed: 1, denied: 1))
        #expect(withoutAdded == counted, "only the added flows (idle and blocked) counted")
        // A newer report state on the row stays.
        var newer = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(newer.apply(open("closed", user: 501, at: 1, host: "closed.example.org")) == nil)
        #expect(
            newer.apply(.report(connectionID: "closed", state: ReportState(disposition: .allowed, sequence: 9, reportedAt: origin + 90), userID: 501)) == nil)
        newer.importLegacy(try rich())
        #expect(newer.connections(limit: 100).first { $0.connectionID == "closed" }?.report?.sequence == 9)
    }

    @Test("a row the archive hid hides here")
    func aRowTheArchiveHidHidesHere() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(h.apply(open("secret", user: 501, at: 10, host: "secret.example.org")) == nil)
        #expect(h.apply(.event(.data(at: origin + 11, connectionID: "secret", bytesIn: 60, bytesOut: 6, userID: 501))) == nil)
        #expect(h.apply(open("quiet", user: 502, at: 60, host: "quiet.example.org")) == nil)
        #expect(h.apply(open("secret", user: 502, at: 60, host: "secret.example.org")) == nil)
        let report = h.importLegacy(try rich())
        #expect(report.hidden == 2, "secret of 501 and quiet of 502; secret of 502 is another flow")
        let ids = Set(h.connections(limit: 100).map { "\($0.userID) \($0.connectionID)" })
        #expect(!ids.contains("501 secret"))
        #expect(!ids.contains("502 quiet"))
        #expect(ids.contains("502 secret"))
        #expect(h.counters(.hidden, scope: .user(501)).bytesIn == 60)
    }

    @Test("importing twice changes nothing")
    func importingTwiceChangesNothing() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(h.apply(open("closed", user: 501, at: 1, host: "closed.example.org")) == nil)
        #expect(h.apply(open("secret", user: 501, at: 10, host: "secret.example.org")) == nil)
        let archive = try rich()
        h.importLegacy(archive)
        let once = h.encodeSnapshot()
        #expect(h.importLegacy(archive) == LegacyImportReport())
        #expect(h.encodeSnapshot() == once)
    }

    @Test("a flow older than the rows is refused and a hidden one is left alone")
    func aFlowOlderThanTheRowsIsRefusedAndAHiddenOneIsLeftAlone() throws {
        var late = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(late.apply(.advance(to: origin + 10 * 86_400)) == nil)
        #expect(late.importLegacy(try rich()).refused == 4, "today's tiers keep 3 days")
        var hidden = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        #expect(hidden.apply(open("idle", user: 501, at: 5, host: "idle.example.org")) == nil)
        #expect(hidden.hide(connectionIDs: ["idle"], userID: 501) == 1)
        let before = hidden.counters(.all, scope: .user(501))
        let report = hidden.importLegacy(try rich())
        #expect(report.added == 3)
        #expect(hidden.connections(limit: 100).first { $0.connectionID == "idle" } == nil, "a flow hidden here is not recreated")
        var others = hidden.counters(.all, scope: .user(501))
        others.subtract(before)
        #expect(others == Counters(bytesIn: 900, bytesOut: 30, connections: 2, allowed: 1, denied: 1))
    }
}
