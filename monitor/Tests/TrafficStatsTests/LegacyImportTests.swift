import CryptoKit
import XCTest

@testable import TrafficStats

/// Import rules 1 to 3 of history-store-design.md, section 4, on the store's value, with the archive `history-rich.enc` the retired
/// store wrote (key 32 bytes of 0x01).
final class LegacyImportTests: XCTestCase {
    private let origin: Int64 = 1_800_000_000
    private let alpha = "/Applications/Alpha.app/Contents/MacOS/Alpha"

    private func rich() throws -> LegacyConnectionHistoryArchive {
        try LegacyConnectionHistoryArchive(
            archive: try GoldenFile.read("ConnectionHistory", "history-rich.enc"), key: SymmetricKey(data: Data(repeating: 1, count: 32)))
    }

    private func open(_ id: String, user: UInt32, at offset: Int64, host: String) -> HistoryOperation {
        .event(.open(at: origin + offset, connectionID: id, codeIdentity: alpha, host: host, remoteAddress: "203.0.113.1", outcome: .allowed, userID: user))
    }

    func testAFlowOnlyTheArchiveHasIsAddedWithItsBytesDetailAndReport() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        let report = h.importLegacy(try rich())
        XCTAssertEqual(report, LegacyImportReport(completed: 0, added: 4, refused: 0, hidden: 0))
        let rows = Dictionary(uniqueKeysWithValues: h.connections(limit: 100).map { ($0.connectionID, $0) })
        let closed = try XCTUnwrap(rows["closed"])
        XCTAssertEqual(closed.userID, 501)
        XCTAssertEqual(closed.codeIdentity, alpha)
        XCTAssertEqual(closed.host, "alias.closed.example.org", "the first verified name, as the service records it")
        XCTAssertEqual(closed.ruleID, "rule-501")
        XCTAssertEqual(closed.outcome, .allowed)
        XCTAssertEqual(closed.firstSeen, origin)
        XCTAssertEqual(closed.closedAt, origin + 70)
        XCTAssertEqual(closed.bytesIn, 900)
        XCTAssertEqual(closed.bytesOut, 30)
        XCTAssertEqual(closed.detail?.verifiedHostnames, ["closed.example.org", "alias.closed.example.org"])
        XCTAssertEqual(closed.report, ReportState(disposition: .allowed, sequence: 2, reportedAt: origin + 70))
        XCTAssertNil(rows["idle"]?.closedAt, "an open flow stays open")
        XCTAssertEqual(rows["blocked"]?.outcome, .denied)
        // The buckets, the totals and the ledger agree with the rows.
        XCTAssertEqual(h.counters(.all, scope: .user(501)), Counters(bytesIn: 902, bytesOut: 31, connections: 3, allowed: 2, denied: 1))
        XCTAssertEqual(h.counters(.all, windowSeconds: 86_400, now: origin + 3_800, scope: .user(501)).bytesIn, 902)
        XCTAssertEqual(h.ledger(of: "closed", userID: 501)?.reduce(0) { $0 + $1.counters.bytesIn }, 900)
        XCTAssertEqual(h.counters(.process, name: "/usr/local/bin/beta", scope: .user(502)).bytesOut, 7)
    }

    func testARowThisStoreHasGetsDetailAndReportButNoCounters() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(h.apply(open("closed", user: 501, at: 1, host: "closed.example.org")))
        XCTAssertNil(h.apply(.event(.data(at: origin + 2, connectionID: "closed", bytesIn: 900, bytesOut: 30, userID: 501))))
        let counted = h.counters(.all, scope: .user(501))
        let report = h.importLegacy(try rich())
        XCTAssertEqual(report.completed, 1)
        XCTAssertEqual(report.added, 3)
        let row = try XCTUnwrap(h.connections(limit: 100).first { $0.connectionID == "closed" })
        XCTAssertEqual(row.detail?.processInstanceID, "audit-token:501-closed")
        XCTAssertEqual(row.report?.sequence, 2)
        XCTAssertNil(row.closedAt, "the row's own state is not rewritten")
        XCTAssertEqual(row.bytesIn, 900)
        var withoutAdded = h.counters(.all, scope: .user(501))
        withoutAdded.subtract(Counters(bytesIn: 2, bytesOut: 1, connections: 2, allowed: 1, denied: 1))
        XCTAssertEqual(withoutAdded, counted, "only the added flows (idle and blocked) counted")
        // A newer report state on the row stays.
        var newer = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(newer.apply(open("closed", user: 501, at: 1, host: "closed.example.org")))
        XCTAssertNil(newer.apply(.report(connectionID: "closed", state: ReportState(disposition: .allowed, sequence: 9, reportedAt: origin + 90), userID: 501)))
        newer.importLegacy(try rich())
        XCTAssertEqual(newer.connections(limit: 100).first { $0.connectionID == "closed" }?.report?.sequence, 9)
    }

    func testARowTheArchiveHidHidesHere() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(h.apply(open("secret", user: 501, at: 10, host: "secret.example.org")))
        XCTAssertNil(h.apply(.event(.data(at: origin + 11, connectionID: "secret", bytesIn: 60, bytesOut: 6, userID: 501))))
        XCTAssertNil(h.apply(open("quiet", user: 502, at: 60, host: "quiet.example.org")))
        XCTAssertNil(h.apply(open("secret", user: 502, at: 60, host: "secret.example.org")))
        let report = h.importLegacy(try rich())
        XCTAssertEqual(report.hidden, 2, "secret of 501 and quiet of 502; secret of 502 is another flow")
        let ids = Set(h.connections(limit: 100).map { "\($0.userID) \($0.connectionID)" })
        XCTAssertFalse(ids.contains("501 secret"))
        XCTAssertFalse(ids.contains("502 quiet"))
        XCTAssertTrue(ids.contains("502 secret"))
        XCTAssertEqual(h.counters(.hidden, scope: .user(501)).bytesIn, 60)
    }

    func testImportingTwiceChangesNothing() throws {
        var h = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(h.apply(open("closed", user: 501, at: 1, host: "closed.example.org")))
        XCTAssertNil(h.apply(open("secret", user: 501, at: 10, host: "secret.example.org")))
        let archive = try rich()
        h.importLegacy(archive)
        let once = h.encodeSnapshot()
        XCTAssertEqual(h.importLegacy(archive), LegacyImportReport())
        XCTAssertEqual(h.encodeSnapshot(), once)
    }

    func testAFlowOlderThanTheRowsIsRefusedAndAHiddenOneIsLeftAlone() throws {
        var late = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(late.apply(.advance(to: origin + 10 * 86_400)))
        XCTAssertEqual(late.importLegacy(try rich()).refused, 4, "today's tiers keep 3 days")
        var hidden = try TrafficHistory(salt: Array(repeating: 3, count: 16))
        XCTAssertNil(hidden.apply(open("idle", user: 501, at: 5, host: "idle.example.org")))
        XCTAssertEqual(hidden.hide(connectionIDs: ["idle"], userID: 501), 1)
        let before = hidden.counters(.all, scope: .user(501))
        let report = hidden.importLegacy(try rich())
        XCTAssertEqual(report.added, 3)
        XCTAssertNil(hidden.connections(limit: 100).first { $0.connectionID == "idle" }, "a flow hidden here is not recreated")
        var others = hidden.counters(.all, scope: .user(501))
        others.subtract(before)
        XCTAssertEqual(others, Counters(bytesIn: 900, bytesOut: 30, connections: 2, allowed: 1, denied: 1))
    }
}
