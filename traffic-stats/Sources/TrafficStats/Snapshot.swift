import Foundation

/// How a per-user snapshot is laid out (SRP-MON-04). The per-user versions share the first-byte space with
/// `TrafficHistory.multiUserSnapshotVersion` (2), which `TrafficHistory.decodeSnapshot` uses to tell a bare per-user snapshot (only
/// ever version 1 at top level) from a multi-user container, so 2 is never a per-user version.
/// - 1: the original layout.
/// - 3: version 1 plus `via` after each connection's outcome.
/// - 4: version 3 plus each tier's forever flag, key cap and sweep flag, each row's overflow shares, detail and report state, the
///   number of swept names and the destination table.
///
/// A snapshot is written in the oldest version that holds it, so a store of the first four tiers with nothing newer stays
/// byte-identical to version 1 or 3 and readable by older builds.
struct SnapshotFormat: Equatable, Sendable {
    let version: UInt8
    var hasVia: Bool { version != UserTrafficHistory.snapshotVersion }
    var isCurrent: Bool { version == UserTrafficHistory.snapshotVersionCurrent }

    init?(version: UInt8) {
        guard [UserTrafficHistory.snapshotVersion, UserTrafficHistory.snapshotVersionWithVia, UserTrafficHistory.snapshotVersionCurrent].contains(version)
        else { return nil }
        self.version = version
    }
}

extension UserTrafficHistory {
    static let snapshotVersion: UInt8 = 1
    static let snapshotVersionWithVia: UInt8 = 3
    static let snapshotVersionCurrent: UInt8 = 4

    /// The oldest per-user version that holds this partition.
    var snapshotFormat: SnapshotFormat {
        let current =
            !configuration.tiers.allSatisfy(\.hasPlainShape) || foldedNames > 0 || !destinations.isEmpty
            || connections.values.contains { $0.detail != nil || $0.report != nil || !$0.overflowed.isEmpty }
        if current { return SnapshotFormat(version: Self.snapshotVersionCurrent)! }
        return SnapshotFormat(version: connections.values.contains { $0.via != nil } ? Self.snapshotVersionWithVia : Self.snapshotVersion)!
    }

    func encodeSnapshot() -> [UInt8] {
        var w = ByteWriter(reserve: 1 << 16)
        let format = snapshotFormat
        w.u8(format.version)
        Self.encodeTiers(configuration.tiers, format: format, into: &w)
        w.raw(salt)
        w.iv(watermark)
        w.iv(nextSweep)
        for table in interns { table.encode(into: &w) }
        for tier in tiers { tier.encode(into: &w) }
        Self.encodeTotals(totals, into: &w)
        w.uv(UInt64(connections.count))
        for (id, c) in connections.sorted(by: { $0.key < $1.key }) { c.encode(id: id, format: format, into: &w) }
        Self.encodeHiddenDigests(hiddenDigests, into: &w)
        Self.encodeRuleUsage(ruleStats, into: &w)
        if format.isCurrent {
            w.uv(foldedNames)
            destinations.encode(into: &w)
        }
        return w.bytes
    }

    static func decodeSnapshot(_ bytes: [UInt8], configuration: HistoryConfiguration) throws -> UserTrafficHistory {
        var r = ByteReader(bytes)
        guard let format = SnapshotFormat(version: try r.u8()) else { throw TrafficStatsError.unsupportedVersion }
        let storedTiers = try decodeTiers(from: &r, format: format, configuration: configuration)
        let salt = try r.raw()
        guard salt.count == 16 else { throw TrafficStatsError.corrupt("salt") }
        var h = try UserTrafficHistory(configuration: configuration, salt: salt)
        h.watermark = try r.iv()
        h.nextSweep = try r.iv()
        guard h.watermark >= 0 else { throw TrafficStatsError.corrupt("watermark") }
        for k in h.interns.indices { h.interns[k] = try KeyTable.decode(from: &r, limit: configuration.maxKeysPerKind) }
        let tables = h.interns
        for table in tables { for name in table.names { _ = h.shared.string(name) } }
        func validKey(_ k: UInt32) -> Bool {
            guard let kind = kindOf(k) else { return false }
            return Int(k & slotMask) < tables[Int(kind.rawValue)].names.count
        }
        func key(_ v: UInt64, noneAllowed: Bool) throws -> UInt32 {
            if noneAllowed, v == UInt64(none) { return none }
            guard v <= UInt64(UInt32.max), validKey(UInt32(v)) else { throw TrafficStatsError.corrupt("connection key") }
            return UInt32(v)
        }
        // A snapshot of the first four tiers leaves the tiers after them empty.
        for i in 0..<storedTiers { h.tiers[i] = try TierBuckets.decode(from: &r, maxEntries: TierBuckets.maxEntries(under: h.keyCaps[i]), validKey: validKey) }
        h.totals = try decodeTotals(from: &r, validKey: validKey)
        let nc = try r.count(minBytes: 20)
        guard nc <= configuration.maxConnections else { throw TrafficStatsError.corrupt("connection count") }
        for _ in 0..<nc {
            let (id, conn) = try Conn.decode(from: &r, format: format, shared: &h.shared, key: key)
            guard h.connections.updateValue(conn, forKey: id) == nil else { throw TrafficStatsError.corrupt("duplicate connection") }
        }
        h.hiddenDigests = try decodeHiddenDigests(from: &r, limit: configuration.maxHiddenDigests)
        h.ruleStats = try decodeRuleUsage(from: &r, limit: configuration.maxRules)
        if format.isCurrent {
            h.foldedNames = try r.uv()
            h.destinations = try DestinationTable.decode(from: &r, limit: configuration.maxDestinations) { try key($0, noneAllowed: $1) }
            for index in h.destinations.entries.indices {
                h.destinations.entries.values[index].address = h.shared.string(h.destinations.entries.values[index].address)
            }
        }
        guard r.atEnd else { throw TrafficStatsError.corrupt("trailing bytes") }
        return h
    }
}
