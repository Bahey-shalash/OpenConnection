import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The fixed values behind the journal tables of `HistoryOperationTests`.
let journalTime: Int64 = 1_800_000_000
let journalDetail = ConnectionDetail(
    processInstanceID: "audit-token:AAEC", assertedHostname: "asserted.example", verifiedHostnames: ["a.example", "b.example"], transport: .udp,
    direction: .incoming, startedAt: 1_800_000_000)

func journalOpen(user: UInt32 = 0, via: String? = nil, detail: ConnectionDetail? = nil, counted: Bool = false) -> HistoryOperation {
    var open = TrafficEvent.open(
        at: journalTime, connectionID: "c", codeIdentity: "/bin/app", host: "a.example", remoteAddress: "192.0.2.1", remotePort: 443, ruleID: "r",
        outcome: .allowed, userID: user, via: via, detail: detail)
    open.wasCounted = counted
    return .event(open)
}

func journalBytes(_ op: HistoryOperation) -> [UInt8] {
    var w = ByteWriter()
    op.encode(into: &w)
    return w.bytes
}

/// The journal tag table and the per-user snapshot versions (history-store-design.md, section 4): the numbers every journal and
/// snapshot was written with, the two new tags, and which content is written in which version.
struct HistoryOperationTests {

    @Test("every journal tag has its number and no other byte is a tag")
    func everyJournalTagHasItsNumberAndNoOtherByteIsATag() {
        let bytes = JournalTag.all.map(\.byte)
        #expect(Set(bytes).count == bytes.count, "no two tags share a number")
        #expect(bytes.sorted() == [1, 2, 3, 4, 5, 17, 18, 19, 33, 34, 35, 49, 65, 81, 97, 113, 129])
        for byte in UInt8.min...UInt8.max where !bytes.contains(byte) {
            #expect(JournalTag(byte: byte) == nil, "\(byte)")
            var r = ByteReader([byte, 0, 0, 0, 0, 0, 0, 0])
            #expect(throws: TrafficStatsError.corrupt("operation tag")) { try HistoryOperation.decode(from: &r) }
        }
    }

    @Test(
        "an operation is written in the oldest form that holds it",
        arguments: [
            (HistoryOperation.advance(to: journalTime), 1),
            (.ruleMatch(ruleID: "r", at: journalTime), 2), (.ruleMatch(ruleID: "r", at: journalTime, userID: 7), 3),
            (.report(connectionID: "c", state: ReportState(disposition: .denied, sequence: 9, reportedAt: journalTime + 3)), 4),
            (.report(connectionID: "c", state: ReportState(disposition: .denied, sequence: 9, reportedAt: journalTime + 3), userID: 7), 5),
            (journalOpen(), 17), (.event(.data(at: journalTime, connectionID: "c", bytesIn: 1, bytesOut: 2)), 18),
            (.event(.close(at: journalTime, connectionID: "c")), 19), (journalOpen(user: 7), 33),
            (.event(.data(at: journalTime, connectionID: "c", bytesIn: 1, bytesOut: 2, userID: 7)), 34),
            (.event(.close(at: journalTime, connectionID: "c", userID: 7)), 35), (journalOpen(via: "/usr/bin/helper"), 49),
            (journalOpen(user: 7, via: "/usr/bin/helper"), 65), (journalOpen(detail: journalDetail), 81),
            (journalOpen(via: "/usr/bin/helper", detail: journalDetail), 81), (journalOpen(user: 7, detail: journalDetail), 97),
            (journalOpen(user: 7, via: "/usr/bin/helper", detail: journalDetail), 97), (journalOpen(detail: journalDetail, counted: true), 113),
            (journalOpen(user: 7, via: "/usr/bin/helper", detail: journalDetail, counted: true), 129)
        ])
    func operationIsWrittenInTheOldestFormThatHoldsIt(op: HistoryOperation, tag: Int) throws {
        let bytes = journalBytes(op)
        #expect(bytes.first == UInt8(tag), "\(op)")
        var r = ByteReader(bytes)
        #expect(try HistoryOperation.decode(from: &r) == op, "round trip of tag \(tag)")
        #expect(r.atEnd)
        for cut in 1..<bytes.count {
            var short = ByteReader(Array(bytes[..<cut]))
            #expect(throws: (any Error).self, "tag \(tag) cut at \(cut)") { try HistoryOperation.decode(from: &short) }
        }
    }

    @Test("detail outside its bounds is damage")
    func detailOutsideItsBoundsIsDamage() throws {
        var many = journalDetail
        many.verifiedHostnames = (0...ConnectionDetail.maxVerifiedHostnames).map { "n\($0).example" }
        var r = ByteReader(journalBytes(journalOpen(detail: many)))
        #expect(throws: (any Error).self) { try HistoryOperation.decode(from: &r) }
        var history = try TrafficHistory()
        #expect(history.apply(journalOpen(detail: many)) == .invalid, "a row keeps at most 64 verified names")
        #expect(history.apply(journalOpen(detail: journalDetail)) == nil)
        #expect(history.connections().first?.detail == journalDetail)
    }

    @Test("a connection that was counted before gets a row and adds only its bytes, and hiding takes no more than those")
    func aCountedConnectionAddsOnlyItsBytes() throws {
        var history = try TrafficHistory(configuration: .allTime)
        #expect(history.apply(journalOpen(counted: true)) == .invalid, "the journal has no form for one without detail")
        #expect(history.apply(journalOpen(detail: journalDetail, counted: true)) == nil)
        #expect(history.counters(.all).connections == 0)
        #expect(history.ruleUsage("r") == nil)
        #expect(history.apply(.event(.data(at: journalTime + 1, connectionID: "c", bytesIn: 5, bytesOut: 7))) == nil)
        history = try TrafficHistory.decodeSnapshot(history.encodeSnapshot(), configuration: .allTime)
        #expect(history.connections().map(\.bytesIn) == [5])
        #expect(history.counters(.process, name: "/bin/app").bytesOut == 7)
        #expect(history.hide(connectionIDs: ["c"]) == 1)
        #expect(history.connections().isEmpty)
        #expect(history.counters(.all).connections == 0 && history.counters(.all).bytesIn == 5)
        #expect(history.counters(.process, name: "/bin/app").isZero)
    }

    @Test("report state is kept on the row and needs one")
    func reportStateIsKeptOnTheRowAndNeedsOne() throws {
        var history = try TrafficHistory()
        let state = ReportState(disposition: .denied, sequence: 4, reportedAt: journalTime + 9)
        #expect(history.apply(.report(connectionID: "c", state: state)) == .unknownConnection)
        #expect(history.users.isEmpty, "a refused report leaves no partition")
        #expect(history.apply(journalOpen()) == nil)
        #expect(history.apply(.report(connectionID: "c", state: state)) == nil)
        #expect(history.connections().first?.report == state)
        #expect(history.now == journalTime, "a report does not move the clock")
        #expect(history.hide(connectionIDs: ["c"]) == 1)
        #expect(history.apply(.report(connectionID: "c", state: state)) == nil, "a hidden connection's report is taken and kept nowhere")
        #expect(history.connections().isEmpty)
    }

    @Test("each snapshot content is written in the version that holds it")
    func snapshotContentIsWrittenInTheVersionThatHoldsIt() throws {
        #expect([UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, UserTrafficHistory.snapshotVersionCurrent] == [1, 3, 4])
        #expect(
            ![UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, UserTrafficHistory.snapshotVersionCurrent].contains(
                TrafficHistory.multiUserSnapshotVersion))
        func version(_ configuration: HistoryConfiguration, _ ops: [HistoryOperation]) throws -> UInt8 {
            var p = try UserTrafficHistory(configuration: configuration, salt: Array(repeating: 1, count: 16))
            for op in ops { #expect(p.apply(op) == nil) }
            let bytes = p.encodeSnapshot()
            #expect(try UserTrafficHistory.decodeSnapshot(bytes, configuration: configuration).encodeSnapshot() == bytes, "decode then encode")
            return bytes[0]
        }
        let plain = HistoryConfiguration()
        #expect(try version(plain, []) == 1)
        #expect(try version(plain, [journalOpen()]) == 1)
        #expect(try version(plain, [journalOpen(via: "/usr/bin/helper")]) == 3)
        #expect(try version(plain, [journalOpen(detail: journalDetail)]) == 4)
        #expect(
            try version(plain, [journalOpen(), .report(connectionID: "c", state: ReportState(disposition: .allowed, sequence: 1, reportedAt: journalTime))])
                == 4)
        #expect(try version(.allTime, []) == 4, "the tiers past 3 days need version 4")
        var tight = HistoryConfiguration()
        tight.maxKeysPerBucket = 4
        let full = (0..<4).map { HistoryOperation.event(.open(at: journalTime, connectionID: "c\($0)", codeIdentity: "/p\($0)", outcome: .allowed)) }
        #expect(try version(tight, Array(full.prefix(3))) == 1)
        #expect(try version(tight, full) == 4, "an overflow share is kept from version 4 on")
        // A bare version 4 is not a top-level format.
        var p = try UserTrafficHistory(configuration: .allTime, salt: Array(repeating: 1, count: 16))
        p.apply(journalOpen())
        #expect(throws: TrafficStatsError.unsupportedVersion) { try TrafficHistory.decodeSnapshot(p.encodeSnapshot(), configuration: .allTime) }
    }

    @Test("version 4 is refused under other tiers and cuts are damage")
    func version4IsRefusedUnderOtherTiersAndCutsAreDamage() throws {
        var h = try TrafficHistory(configuration: .allTime, salt: Array(repeating: 2, count: 16))
        #expect(h.apply(journalOpen(user: 501, via: "/usr/bin/helper", detail: journalDetail)) == nil)
        #expect(h.apply(.event(.data(at: journalTime + 1, connectionID: "c", bytesIn: 5, bytesOut: 6, userID: 501))) == nil)
        let bytes = h.encodeSnapshot()
        #expect(try TrafficHistory.decodeSnapshot(bytes, configuration: .allTime).encodeSnapshot() == bytes)
        var otherCap = HistoryConfiguration.allTime
        otherCap.tiers[5].bucketKeyCap = 1_000
        for other in [HistoryConfiguration(), otherCap] {
            #expect(throws: TrafficStatsError.configurationMismatch) { try TrafficHistory.decodeSnapshot(bytes, configuration: other) }
        }
        for cut in stride(from: 0, to: bytes.count, by: max(1, bytes.count / 80)) {
            #expect(throws: (any Error).self, "cut at \(cut)") { try TrafficHistory.decodeSnapshot(Array(bytes[..<cut]), configuration: .allTime) }
        }
    }

    @Test("journal encoding keeps userless records old format")
    func journalEncodingKeepsUserlessRecordsOldFormat() throws {
        var w = ByteWriter()
        HistoryOperation.event(.close(at: journalTime, connectionID: "x")).encode(into: &w)
        #expect(w.bytes[0] == 19, "user 0 keeps the original tag, so old journals and new readers agree")
        var w2 = ByteWriter()
        HistoryOperation.event(.close(at: journalTime, connectionID: "x", userID: 501)).encode(into: &w2)
        #expect(w2.bytes[0] == 35)
        var r = ByteReader(w2.bytes)
        #expect(try HistoryOperation.decode(from: &r) == .event(.close(at: journalTime, connectionID: "x", userID: 501)))
        var w3 = ByteWriter()
        HistoryOperation.ruleMatch(ruleID: "r", at: 5, userID: 7).encode(into: &w3)
        var r3 = ByteReader(w3.bytes)
        #expect(try HistoryOperation.decode(from: &r3) == .ruleMatch(ruleID: "r", at: 5, userID: 7))
        // A user-tagged record claiming user 0 is not something we write, so it is refused.
        var forged = ByteReader([33, 0, 5, 0x78, 0])
        #expect(throws: (any Error).self) { try HistoryOperation.decode(from: &forged) }
    }

    @Test(
        "a nameless event is written with a plain journal tag",
        arguments: [
            (TrafficEvent.nameless(.open, at: journalTime, outcome: .denied), 17),
            (.nameless(.data, at: journalTime, bytesIn: 5, userID: 7), 34)
        ])
    func namelessEventIsWrittenWithAPlainJournalTag(event: TrafficEvent, tag: Int) throws {
        var w = ByteWriter()
        HistoryOperation.event(event).encode(into: &w)
        #expect(w.bytes.first == UInt8(tag))
        var r = ByteReader(w.bytes)
        #expect(try HistoryOperation.decode(from: &r) == .event(event))
    }
}
