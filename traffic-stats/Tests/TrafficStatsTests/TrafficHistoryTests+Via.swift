import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The helper path `via` of a connection: the snapshot versions that carry it, its bounds and its fate when the connection is hidden.
extension TrafficHistoryTests {
    private var t0: Int64 { 1_800_000_000 }

    @Test("snapshot round trip writes version 3 only when a helper exists")
    func snapshotRoundTripWritesVersion3OnlyWhenAHelperExists() throws {
        var h = try make(salt: 9)
        #expect(h.apply(.event(viaOpen(t0, "a", user: 501, via: nil))) == nil)
        let plain = h.encodeSnapshot()
        #expect(plain[0] == 2)
        #expect(h.partitions[501]!.encodeSnapshot()[0] == 1, "no helper: the per-user snapshot is still version 1, byte-identical")
        #expect(h.apply(.event(viaOpen(t0 + 1, "b", user: 501, via: viaHelper))) == nil)
        #expect(h.apply(.event(viaOpen(t0 + 1, "b", user: 502, via: nil))) == nil)
        let enc = h.encodeSnapshot()
        #expect(enc[0] == 2, "the multi-user container keeps its version")
        #expect(h.partitions[501]!.encodeSnapshot()[0] == 3)
        #expect(h.partitions[502]!.encodeSnapshot()[0] == 1, "a partition without a helper keeps the old format")
        let back = try TrafficHistory.decodeSnapshot(enc, configuration: HistoryConfiguration())
        #expect(back.encodeSnapshot() == enc)
        let rows = Dictionary(uniqueKeysWithValues: back.connections(scope: .user(501)).map { ($0.connectionID, $0.via) })
        #expect(rows["b"] == .some(viaHelper))
        #expect(rows["a"] == .some(nil))
        #expect(back.connections(scope: .user(502)).first?.via == nil)
        for cut in stride(from: 0, to: enc.count, by: max(1, enc.count / 60)) {
            #expect(throws: (any Error).self, "cut at \(cut)") { try TrafficHistory.decodeSnapshot(Array(enc[..<cut]), configuration: HistoryConfiguration()) }
        }
    }

    @Test("the snapshot version numbers do not collide")
    func snapshotVersionNumbersDoNotCollide() {
        let versions: [UInt8] = [UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, TrafficHistory.multiUserSnapshotVersion]
        #expect(Set(versions).count == 3)
        #expect(versions == [1, 3, 2])
    }

    @Test("version 1 snapshots still decode without via")
    func version1SnapshotsStillDecodeWithoutVia() throws {
        // Bare per-user version 1 (the single-user format) loads as user 0 with no helper.
        var legacy = try UserTrafficHistory(configuration: HistoryConfiguration(), salt: Array(repeating: 1, count: 16))
        legacy.apply(.event(viaOpen(t0, "L", proc: "old.app", via: nil)))
        legacy.apply(.event(.data(at: t0 + 1, connectionID: "L", bytesIn: 77, bytesOut: 0)))
        let bytes = legacy.encodeSnapshot()
        #expect(bytes[0] == 1)
        let back = try TrafficHistory.decodeSnapshot(bytes, configuration: HistoryConfiguration())
        #expect(back.users == [0])
        #expect(back.connections().first?.via == nil)
        #expect(back.counters(.all).bytesIn == 77)
        // A bare version 3 snapshot is not a top-level format and is refused, not misread as the container.
        var withVia = legacy
        withVia.apply(.event(viaOpen(t0 + 2, "V")))
        let v3 = withVia.encodeSnapshot()
        #expect(v3[0] == 3)
        #expect(throws: TrafficStatsError.unsupportedVersion) { try TrafficHistory.decodeSnapshot(v3, configuration: HistoryConfiguration()) }
        // ...but the per-user decoder reads both.
        let d = try UserTrafficHistory.decodeSnapshot(v3, configuration: HistoryConfiguration())
        #expect(d.connections["V"]?.via == viaHelper)
        #expect(d.connections["L"]?.via == nil)
        // A version 3 stream whose via is too long is corrupt.
        var long = d
        long.connections["V"]!.via = String(repeating: "x", count: ByteReader.maxString + 1)
        #expect(throws: (any Error).self) { try UserTrafficHistory.decodeSnapshot(long.encodeSnapshot(), configuration: HistoryConfiguration()) }
    }

    @Test("overlong via is rejected like code identity")
    func overlongViaIsRejectedLikeCodeIdentity() throws {
        var h = try make(salt: 9)
        let long = String(repeating: "x", count: ByteReader.maxString + 1)
        #expect(h.apply(.event(viaOpen(t0, "c", via: long))) == .invalid)
        #expect(h.apply(.event(viaOpen(t0, "c", proc: long, via: nil))) == .invalid)
        #expect(h.apply(.event(viaOpen(t0, "c", via: String(repeating: "x", count: ByteReader.maxString)))) == nil)
        #expect(h.apply(.event(viaOpen(t0, "d", via: ""))) == nil)
        #expect(h.connections().first { $0.connectionID == "d" }?.via == nil, "an empty helper path means no helper")
    }

    @Test("hide drops via with the connection")
    func hideDropsViaWithTheConnection() throws {
        var h = try make(salt: 9)
        #expect(h.apply(.event(viaOpen(t0, "c"))) == nil)
        #expect(h.hide(connectionIDs: ["c"]) == 1)
        #expect(h.connections().count == 0)
        let back = try TrafficHistory.decodeSnapshot(h.encodeSnapshot(), configuration: HistoryConfiguration())
        #expect(back.partitions[0]!.encodeSnapshot()[0] == 1)
        #expect(String(decoding: h.encodeSnapshot(), as: UTF8.self).range(of: "ssh") == nil)
    }
}
