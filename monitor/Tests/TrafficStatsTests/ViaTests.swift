import XCTest
import CryptoKit
@testable import TrafficStats

private let t0: Int64 = 1_800_000_000
private let fixedClock: @Sendable () -> Int64 = { 1_900_000_000 }
private let helper = "/usr/bin/ssh"
private let app = "/Applications/VSCodium.app/Contents/MacOS/Electron"

private func open(_ at: Int64, _ id: String, user: UInt32 = 0, proc: String = app, via: String? = helper) -> TrafficEvent {
    .open(
        at: at, connectionID: id, codeIdentity: proc, host: "host.example.com", remoteAddress: "203.0.113.5", remotePort: 22, ruleID: "r1", outcome: .allowed,
        userID: user, via: via)
}

final class ViaTests: XCTestCase {
    func make() throws -> TrafficHistory { try TrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 9, count: 16)) }
    func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("octvia-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u
    }
    func roundTrip(_ op: HistoryOperation) throws -> (tag: UInt8, op: HistoryOperation) {
        var w = ByteWriter()
        op.encode(into: &w)
        var r = ByteReader(w.bytes)
        let back = try HistoryOperation.decode(from: &r)
        XCTAssertTrue(r.atEnd)
        return (w.bytes[0], back)
    }

    // MARK: journal

    func testJournalTagsForOpenWithViaAndOldTagsUnchanged() throws {
        let a = try roundTrip(.event(open(t0, "c", via: helper)))
        XCTAssertEqual(a.tag, 49)
        XCTAssertEqual(a.op, .event(open(t0, "c", via: helper)))
        let b = try roundTrip(.event(open(t0, "c", user: 501, via: helper)))
        XCTAssertEqual(b.tag, 65)
        XCTAssertEqual(b.op, .event(open(t0, "c", user: 501, via: helper)))
        // Without a helper the bytes are exactly what the earlier format wrote.
        XCTAssertEqual(try roundTrip(.event(open(t0, "c", via: nil))).tag, 17)
        XCTAssertEqual(try roundTrip(.event(open(t0, "c", user: 501, via: nil))).tag, 33)
        XCTAssertEqual(try roundTrip(.event(.data(at: t0, connectionID: "c", bytesIn: 1, bytesOut: 2))).tag, 18)
        XCTAssertEqual(try roundTrip(.event(.close(at: t0, connectionID: "c", userID: 9))).tag, 35)
    }

    func testOldFormatOpenBytesStillDecodeWithoutVia() throws {
        // Hand-assembled records in the earlier layout: tag 17 (user 0) and tag 33 (user 7).
        func body(_ w: inout ByteWriter) {
            w.iv(t0)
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
        guard case .event(let e1) = try HistoryOperation.decode(from: &r1) else { return XCTFail() }
        XCTAssertNil(e1.via)
        XCTAssertEqual(e1.userID, 0)
        XCTAssertEqual(e1.codeIdentity, "app.A")
        XCTAssertEqual(e1.outcome, .denied)
        XCTAssertTrue(r1.atEnd)
        var w2 = ByteWriter()
        w2.u8(33)
        w2.uv(7)
        body(&w2)
        var r2 = ByteReader(w2.bytes)
        guard case .event(let e2) = try HistoryOperation.decode(from: &r2) else { return XCTFail() }
        XCTAssertNil(e2.via)
        XCTAssertEqual(e2.userID, 7)
        XCTAssertTrue(r2.atEnd)
        // The encoder reproduces those bytes for events without a helper.
        var again = ByteWriter()
        HistoryOperation.event(e1).encode(into: &again)
        XCTAssertEqual(again.bytes, w1.bytes)
    }

    func testViaTagsRejectMalformedRecords() {
        var truncated = ByteWriter()
        HistoryOperation.event(open(t0, "c")).encode(into: &truncated)
        for cut in 0..<truncated.bytes.count {
            var r = ByteReader(Array(truncated.bytes[..<cut]))
            XCTAssertThrowsError(try HistoryOperation.decode(from: &r), "cut at \(cut)")
        }
        // Tag 65 must carry a non-zero user, like tag 33.
        var forged = ByteReader([65, 0, 0, 0])
        XCTAssertThrowsError(try HistoryOperation.decode(from: &forged))
    }

    func testPersistentJournalReplayKeepsViaAndAppCounters() async throws {
        let dir = tempDir()
        let key = SymmetricKey(size: .bits256)
        let s1 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)
        let r = try await s1.ingest([
            open(t0, "c1", user: 501), open(t0, "c2", user: 0), open(t0, "c3", user: 501, via: nil),
            .data(at: t0 + 1, connectionID: "c1", bytesIn: 40, bytesOut: 2, userID: 501)
        ])
        XCTAssertEqual(r.accepted, 4)
        let expected = await s1.history.encodeSnapshot()
        let s2 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)  // journal replay only
        let h = await s2.history
        XCTAssertEqual(h.encodeSnapshot(), expected)
        let rows501 = h.connections(scope: .user(501))
        XCTAssertEqual(rows501.first { $0.connectionID == "c1" }?.via, helper)
        XCTAssertNil(rows501.first { $0.connectionID == "c3" }?.via)
        XCTAssertEqual(h.connections(scope: .user(0)).first?.via, helper)
        XCTAssertEqual(h.topProcesses(windowSeconds: nil, scope: .user(501)).first?.name, app, "counters stay keyed by the app, not the helper")
        XCTAssertNil(h.topProcesses(windowSeconds: nil).first { $0.name == helper })
        try await s2.compact()
        let s3 = try PersistentTrafficHistory(directory: dir, key: key, clock: fixedClock)  // snapshot
        let h3 = await s3.history
        XCTAssertEqual(h3.connections(scope: .user(501)).first { $0.connectionID == "c1" }?.via, helper)
    }

    // MARK: snapshot

    func testSnapshotRoundTripWritesVersion3OnlyWhenAHelperExists() throws {
        var h = try make()
        XCTAssertNil(h.apply(.event(open(t0, "a", user: 501, via: nil))))
        let plain = h.encodeSnapshot()
        XCTAssertEqual(plain[0], 2)
        XCTAssertEqual(h.partitions[501]!.encodeSnapshot()[0], 1, "no helper: the per-user snapshot is still version 1, byte-identical")
        XCTAssertNil(h.apply(.event(open(t0 + 1, "b", user: 501, via: helper))))
        XCTAssertNil(h.apply(.event(open(t0 + 1, "b", user: 502, via: nil))))
        let enc = h.encodeSnapshot()
        XCTAssertEqual(enc[0], 2, "the multi-user container keeps its version")
        XCTAssertEqual(h.partitions[501]!.encodeSnapshot()[0], 3)
        XCTAssertEqual(h.partitions[502]!.encodeSnapshot()[0], 1, "a partition without a helper keeps the old format")
        let back = try TrafficHistory.decodeSnapshot(enc, configuration: HistoryConfiguration())
        XCTAssertEqual(back.encodeSnapshot(), enc)
        let rows = Dictionary(uniqueKeysWithValues: back.connections(scope: .user(501)).map { ($0.connectionID, $0.via) })
        XCTAssertEqual(rows["b"], .some(helper))
        XCTAssertEqual(rows["a"], .some(nil))
        XCTAssertNil(back.connections(scope: .user(502)).first?.via)
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 60)) {
            XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(Array(enc[..<cut]), configuration: HistoryConfiguration()), "cut at \(cut)")
        }
    }

    func testVersionNumbersDoNotCollide() {
        let versions: [UInt8] = [UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, TrafficHistory.multiUserSnapshotVersion]
        XCTAssertEqual(Set(versions).count, 3)
        XCTAssertEqual(versions, [1, 3, 2])
    }

    func testVersion1SnapshotsStillDecodeWithoutVia() throws {
        // Bare per-user version 1 (the single-user format) loads as user 0 with no helper.
        var legacy = try UserTrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 1, count: 16))
        legacy.apply(.event(open(t0, "L", proc: "old.app", via: nil)))
        legacy.apply(.event(.data(at: t0 + 1, connectionID: "L", bytesIn: 77, bytesOut: 0)))
        let bytes = legacy.encodeSnapshot()
        XCTAssertEqual(bytes[0], 1)
        let back = try TrafficHistory.decodeSnapshot(bytes, configuration: HistoryConfiguration())
        XCTAssertEqual(back.users, [0])
        XCTAssertNil(back.connections().first?.via)
        XCTAssertEqual(back.counters(.all).bytesIn, 77)
        // A bare version 3 snapshot is not a top-level format and is refused, not misread as the container.
        var withVia = legacy
        withVia.apply(.event(open(t0 + 2, "V")))
        let v3 = withVia.encodeSnapshot()
        XCTAssertEqual(v3[0], 3)
        XCTAssertThrowsError(try TrafficHistory.decodeSnapshot(v3, configuration: HistoryConfiguration())) {
            XCTAssertEqual($0 as? TrafficStatsError, .unsupportedVersion)
        }
        // ...but the per-user decoder reads both.
        let d = try UserTrafficHistory.decodeSnapshot(v3, configuration: HistoryConfiguration())
        XCTAssertEqual(d.connections["V"]?.via, helper)
        XCTAssertNil(d.connections["L"]?.via)
        // A version 3 stream whose via is too long is corrupt.
        var long = d
        long.connections["V"]!.via = String(repeating: "x", count: ByteReader.maxString + 1)
        XCTAssertThrowsError(try UserTrafficHistory.decodeSnapshot(long.encodeSnapshot(), configuration: HistoryConfiguration()))
    }

    // MARK: validation

    func testOverlongViaIsRejectedLikeCodeIdentity() throws {
        var h = try make()
        let long = String(repeating: "x", count: ByteReader.maxString + 1)
        XCTAssertEqual(h.apply(.event(open(t0, "c", via: long))), .invalid)
        XCTAssertEqual(h.apply(.event(open(t0, "c", proc: long, via: nil))), .invalid)
        XCTAssertNil(h.apply(.event(open(t0, "c", via: String(repeating: "x", count: ByteReader.maxString)))))
        XCTAssertNil(h.apply(.event(open(t0, "d", via: ""))))
        XCTAssertNil(h.connections().first { $0.connectionID == "d" }?.via, "an empty helper path means no helper")
    }

    func testHideDropsViaWithTheConnection() throws {
        var h = try make()
        XCTAssertNil(h.apply(.event(open(t0, "c"))))
        XCTAssertEqual(h.hide(connectionIDs: ["c"]), 1)
        XCTAssertEqual(h.connections().count, 0)
        let back = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: HistoryConfiguration())
        XCTAssertEqual(back.partitions[0]!.encodeSnapshot()[0], 1)
        XCTAssertNil(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "ssh"))
    }
}
