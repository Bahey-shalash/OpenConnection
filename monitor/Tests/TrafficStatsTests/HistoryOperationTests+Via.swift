import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The `via` tags of the journal and the old layouts that must still decode.
extension HistoryOperationTests {
    func roundTrip(_ op: HistoryOperation) throws -> (tag: UInt8, op: HistoryOperation) {
        var w = ByteWriter()
        op.encode(into: &w)
        var r = ByteReader(w.bytes)
        let back = try HistoryOperation.decode(from: &r)
        #expect(r.atEnd)
        return (w.bytes[0], back)
    }

    @Test("journal tags for open with via and old tags unchanged")
    func journalTagsForOpenWithViaAndOldTagsUnchanged() throws {
        let a = try roundTrip(.event(viaOpen(journalTime, "c", via: viaHelper)))
        #expect(a.tag == 49)
        #expect(a.op == .event(viaOpen(journalTime, "c", via: viaHelper)))
        let b = try roundTrip(.event(viaOpen(journalTime, "c", user: 501, via: viaHelper)))
        #expect(b.tag == 65)
        #expect(b.op == .event(viaOpen(journalTime, "c", user: 501, via: viaHelper)))
        // Without a helper the bytes are exactly what the earlier format wrote.
        #expect(try roundTrip(.event(viaOpen(journalTime, "c", via: nil))).tag == 17)
        #expect(try roundTrip(.event(viaOpen(journalTime, "c", user: 501, via: nil))).tag == 33)
        #expect(try roundTrip(.event(.data(at: journalTime, connectionID: "c", bytesIn: 1, bytesOut: 2))).tag == 18)
        #expect(try roundTrip(.event(.close(at: journalTime, connectionID: "c", userID: 9))).tag == 35)
    }

    @Test("old format open bytes still decode without via")
    func oldFormatOpenBytesStillDecodeWithoutVia() throws {
        // Hand-assembled records in the earlier layout: tag 17 (user 0) and tag 33 (user 7).
        func body(_ w: inout ByteWriter) {
            w.iv(journalTime)
            w.string("c")
            w.string("app.A")
            w.optString("h.example.org")
            w.optString(nil)
            w.optString("192.0.2.1")
            w.u16(443)
            w.optString(nil)
            w.u8(Outcome.denied.rawValue)
        }
        var w1 = ByteWriter()
        w1.u8(17)
        body(&w1)
        var r1 = ByteReader(w1.bytes)
        guard case .event(let e1) = try HistoryOperation.decode(from: &r1) else {
            Issue.record("the record does not decode to an event")
            return
        }
        #expect(e1.via == nil)
        #expect(e1.userID == 0)
        #expect(e1.codeIdentity == "app.A")
        #expect(e1.outcome == .denied)
        #expect(r1.atEnd)
        var w2 = ByteWriter()
        w2.u8(33)
        w2.uv(7)
        body(&w2)
        var r2 = ByteReader(w2.bytes)
        guard case .event(let e2) = try HistoryOperation.decode(from: &r2) else {
            Issue.record("the record does not decode to an event")
            return
        }
        #expect(e2.via == nil)
        #expect(e2.userID == 7)
        #expect(r2.atEnd)
        // The encoder reproduces those bytes for events without a helper.
        var again = ByteWriter()
        HistoryOperation.event(e1).encode(into: &again)
        #expect(again.bytes == w1.bytes)
    }

    @Test("via tags reject malformed records")
    func viaTagsRejectMalformedRecords() {
        var truncated = ByteWriter()
        HistoryOperation.event(viaOpen(journalTime, "c")).encode(into: &truncated)
        for cut in 0..<truncated.bytes.count {
            var r = ByteReader(Array(truncated.bytes[..<cut]))
            #expect(throws: (any Error).self, "cut at \(cut)") { try HistoryOperation.decode(from: &r) }
        }
        // Tag 65 must carry a non-zero user, like tag 33.
        var forged = ByteReader([65, 0, 0, 0])
        #expect(throws: (any Error).self) { try HistoryOperation.decode(from: &forged) }
    }
}
