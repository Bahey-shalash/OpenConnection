import XCTest

@testable import TrafficStats

/// The journal tag table and the per-user snapshot versions (history-store-design.md, section 4): the numbers every journal and
/// snapshot was written with, the two new tags, and which content is written in which version.
final class JournalAndVersionTableTests: XCTestCase {
    private let t0: Int64 = 1_800_000_000
    private let detail = ConnectionDetail(
        processInstanceID: "audit-token:AAEC", assertedHostname: "asserted.example", verifiedHostnames: ["a.example", "b.example"], transport: .udp,
        direction: .incoming, startedAt: 1_800_000_000)

    private func open(user: UInt32 = 0, via: String? = nil, detail: ConnectionDetail? = nil) -> HistoryOperation {
        .event(
            .open(
                at: t0, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", remoteAddress: "192.0.2.1", remotePort: 443, ruleID: "r",
                outcome: .allowed, userID: user, via: via, detail: detail))
    }

    private func encoded(_ op: HistoryOperation) -> [UInt8] {
        var w = ByteWriter()
        op.encode(into: &w)
        return w.bytes
    }

    func testEveryTagNumberAndNothingElse() {
        let bytes = JournalTag.all.map(\.byte)
        XCTAssertEqual(Set(bytes).count, bytes.count, "no two tags share a number")
        XCTAssertEqual(bytes.sorted(), [1, 2, 3, 4, 5, 17, 18, 19, 33, 34, 35, 49, 65, 81, 97])
        for byte in UInt8.min...UInt8.max where !bytes.contains(byte) {
            XCTAssertNil(JournalTag(byte: byte), "\(byte)")
            var r = ByteReader([byte, 0, 0, 0, 0, 0, 0, 0])
            XCTAssertThrowsError(try HistoryOperation.decode(from: &r)) { XCTAssertEqual($0 as? TrafficStatsError, .corrupt("operation tag")) }
        }
    }

    func testEachOperationIsWrittenInTheOldestFormThatHoldsIt() throws {
        let report = ReportState(disposition: .denied, sequence: 9, reportedAt: t0 + 3)
        let table: [(HistoryOperation, UInt8)] = [
            (.advance(to: t0), 1),
            (.ruleMatch(ruleID: "r", at: t0), 2), (.ruleMatch(ruleID: "r", at: t0, userID: 7), 3),
            (.report(connectionID: "c", state: report), 4), (.report(connectionID: "c", state: report, userID: 7), 5),
            (open(), 17), (.event(.data(at: t0, connectionID: "c", bytesIn: 1, bytesOut: 2)), 18), (.event(.close(at: t0, connectionID: "c")), 19),
            (open(user: 7), 33), (.event(.data(at: t0, connectionID: "c", bytesIn: 1, bytesOut: 2, userID: 7)), 34),
            (.event(.close(at: t0, connectionID: "c", userID: 7)), 35),
            (open(via: "/usr/bin/helper"), 49), (open(user: 7, via: "/usr/bin/helper"), 65),
            (open(detail: detail), 81), (open(via: "/usr/bin/helper", detail: detail), 81), (open(user: 7, detail: detail), 97),
            (open(user: 7, via: "/usr/bin/helper", detail: detail), 97)
        ]
        for (op, tag) in table {
            let bytes = encoded(op)
            XCTAssertEqual(bytes.first, tag, "\(op)")
            var r = ByteReader(bytes)
            XCTAssertEqual(try HistoryOperation.decode(from: &r), op, "round trip of tag \(tag)")
            XCTAssertTrue(r.atEnd)
            for cut in 1..<bytes.count {
                var short = ByteReader(Array(bytes[..<cut]))
                XCTAssertThrowsError(try HistoryOperation.decode(from: &short), "tag \(tag) cut at \(cut)")
            }
        }
    }

    func testDetailOutsideItsBoundsIsDamage() throws {
        var many = detail
        many.verifiedHostnames = (0...ConnectionDetail.maxVerifiedHostnames).map { "n\($0).example" }
        var r = ByteReader(encoded(open(detail: many)))
        XCTAssertThrowsError(try HistoryOperation.decode(from: &r))
        var history = try TrafficHistory()
        XCTAssertEqual(history.apply(open(detail: many)), .invalid, "a row keeps at most 64 verified names")
        XCTAssertNil(history.apply(open(detail: detail)))
        XCTAssertEqual(history.connections().first?.detail, detail)
    }

    func testReportStateIsKeptOnTheRowAndNeedsOne() throws {
        var history = try TrafficHistory()
        let state = ReportState(disposition: .denied, sequence: 4, reportedAt: t0 + 9)
        XCTAssertEqual(history.apply(.report(connectionID: "c", state: state)), .unknownConnection)
        XCTAssertTrue(history.users.isEmpty, "a refused report leaves no partition")
        XCTAssertNil(history.apply(open()))
        XCTAssertNil(history.apply(.report(connectionID: "c", state: state)))
        XCTAssertEqual(history.connections().first?.report, state)
        XCTAssertEqual(history.now, t0, "a report does not move the clock")
        XCTAssertEqual(history.hide(connectionIDs: ["c"]), 1)
        XCTAssertNil(history.apply(.report(connectionID: "c", state: state)), "a hidden connection's report is taken and kept nowhere")
        XCTAssertTrue(history.connections().isEmpty)
    }

    func testVersionTable() throws {
        XCTAssertEqual(
            [UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, UserTrafficHistory.snapshotVersionCurrent], [1, 3, 4])
        XCTAssertFalse(
            [UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, UserTrafficHistory.snapshotVersionCurrent].contains(
                TrafficHistory.multiUserSnapshotVersion))
        func version(_ configuration: HistoryConfiguration, _ ops: [HistoryOperation]) throws -> UInt8 {
            var p = try UserTrafficHistory(configuration: configuration, salt: Array(repeating: 1, count: 16))
            for op in ops { XCTAssertNil(p.apply(op)) }
            let bytes = p.encodeSnapshot()
            XCTAssertEqual(try UserTrafficHistory.decodeSnapshot(bytes, configuration: configuration).encodeSnapshot(), bytes, "decode then encode")
            return bytes[0]
        }
        let plain = HistoryConfiguration()
        XCTAssertEqual(try version(plain, []), 1)
        XCTAssertEqual(try version(plain, [open()]), 1)
        XCTAssertEqual(try version(plain, [open(via: "/usr/bin/helper")]), 3)
        XCTAssertEqual(try version(plain, [open(detail: detail)]), 4)
        XCTAssertEqual(try version(plain, [open(), .report(connectionID: "c", state: ReportState(disposition: .allowed, sequence: 1, reportedAt: t0))]), 4)
        XCTAssertEqual(try version(.allTime, []), 4, "the tiers past 3 days need version 4")
        var tight = HistoryConfiguration()
        tight.maxKeysPerBucket = 4
        let full = (0..<4).map { HistoryOperation.event(.open(at: t0, connectionID: "c\($0)", codeIdentity: "/p\($0)", outcome: .allowed)) }
        XCTAssertEqual(try version(tight, Array(full.prefix(3))), 1)
        XCTAssertEqual(try version(tight, full), 4, "an overflow share is kept from version 4 on")
        // A bare version 4 is not a top-level format.
        var p = try UserTrafficHistory(configuration: .allTime, salt: Array(repeating: 1, count: 16))
        p.apply(open())
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(p.encodeSnapshot(), configuration: .allTime)) {
            XCTAssertEqual($0 as? TrafficStatsError, .unsupportedVersion)
        }
    }

    func testVersion4IsRefusedUnderOtherTiersAndCutsAreDamage() throws {
        var h = try TrafficHistory(configuration: .allTime, salt: Array(repeating: 2, count: 16))
        XCTAssertNil(h.apply(open(user: 501, via: "/usr/bin/helper", detail: detail)))
        XCTAssertNil(h.apply(.event(.data(at: t0 + 1, connectionID: "c", bytesIn: 5, bytesOut: 6, userID: 501))))
        let bytes = h.encodeSnapshot()
        XCTAssertEqual(try TrafficHistory.decodeSnapshot(bytes, configuration: .allTime).encodeSnapshot(), bytes)
        var otherCap = HistoryConfiguration.allTime
        otherCap.tiers[5].bucketKeyCap = 1_000
        for other in [HistoryConfiguration(), otherCap] {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(bytes, configuration: other)) {
                XCTAssertEqual($0 as? TrafficStatsError, .configurationMismatch)
            }
        }
        for cut in stride(from: 0, to: bytes.count, by: max(1, bytes.count / 80)) {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(Array(bytes[..<cut]), configuration: .allTime), "cut at \(cut)")
        }
    }
}
