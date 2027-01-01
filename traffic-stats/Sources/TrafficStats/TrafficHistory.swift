import Foundation
import CryptoKit

/// Multi-user, multi-resolution traffic history.
///
/// One store holds an independent partition per user ID. Every event carries the user it belongs to
/// (`TrafficEvent.userID`), and every query takes a `UserScope`: `.user(uid)` sees only that user's partition,
/// `.all` is the administrator view over the sum of all partitions. Partitions never share counters, key tables,
/// connection IDs or hidden digests, so a connection ID can repeat across users without interaction and hiding
/// one user's connection cannot alter another user's data. All partitions share one clock.
///
/// A value type: the persistence actor owns the live copy and hands out immutable copies for queries.
/// Whether a caller may use `.all` is the caller's authorization decision; this type cannot authenticate anyone.
public struct TrafficHistory: Sendable {
    public let configuration: HistoryConfiguration
    /// Store-level random value, persisted in the snapshot. Each partition's hidden-ID salt is derived from it and the
    /// user ID, so replaying a journal into a restored store recreates the same partitions byte for byte.
    var storeSalt: [UInt8]
    var partitions: [UInt32: UserTrafficHistory] = [:]
    var watermark: Int64 = 0

    public init(configuration: HistoryConfiguration = HistoryConfiguration(), salt: [UInt8]? = nil) throws {
        try configuration.validate()
        self.configuration = configuration
        self.storeSalt = salt ?? (0..<16).map { _ in UInt8.random(in: 0...255) }
        guard storeSalt.count == 16 else { throw TrafficStatsError.invalidConfiguration("salt must be 16 bytes") }
    }

    // MARK: Partitions

    /// User IDs that currently have a partition, ascending.
    public var users: [UInt32] { partitions.keys.sorted() }

    func targets(_ scope: UserScope) -> [(UInt32, UserTrafficHistory)] {
        switch scope {
        case .all: return partitions.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        case .user(let u): return partitions[u].map { [(u, $0)] } ?? []
        case .users(let users): return users.sorted().compactMap { user in partitions[user].map { (user, $0) } }
        }
    }

    mutating func syncClock(from p: UserTrafficHistory) {
        guard p.watermark > watermark else { return }
        watermark = p.watermark
        for k in partitions.keys { partitions[k]!.advance(to: watermark) }
    }

    func partitionSalt(_ user: UInt32) -> [UInt8] {
        var h = SHA256()
        h.update(data: storeSalt)
        withUnsafeBytes(of: user.littleEndian) { h.update(bufferPointer: $0) }
        return Array(h.finalize().prefix(16))
    }

    // MARK: Ingestion

    /// Applies one operation. Returns nil when accepted.
    @discardableResult
    public mutating func apply(_ op: HistoryOperation) -> RejectReason? {
        switch op {
        case .advance(let t):
            guard t >= 0, t <= UserTrafficHistory.maxTime else { return .invalid }
            if t > watermark {
                watermark = t
                for k in partitions.keys { partitions[k]!.advance(to: t) }
            }
            return nil
        case .ruleMatch(_, _, let user), .report(_, _, let user):
            return route(op, user: user)
        case .event(let e):
            return route(op, user: e.userID)
        }
    }

    private mutating func route(_ op: HistoryOperation, user: UInt32) -> RejectReason? {
        if partitions[user] != nil {
            let why = partitions[user]!.apply(op)
            syncClock(from: partitions[user]!)
            return why
        }
        guard partitions.count < configuration.maxUsers else { return .capacity }
        guard var fresh = try? UserTrafficHistory(configuration: configuration, salt: partitionSalt(user)) else { return .invalid }
        fresh.advance(to: watermark)
        let why = fresh.apply(op)
        // A rejected first event must not leave an empty partition behind.
        if why == nil || !fresh.isEmpty {
            partitions[user] = fresh
            syncClock(from: fresh)
        }
        return why
    }

    /// Records a rule match that has no traffic event (for example a rule evaluated but the connection never opened).
    public mutating func recordRuleMatch(ruleID: String, at: Int64, userID: UInt32 = 0) -> RejectReason? {
        apply(.ruleMatch(ruleID: ruleID, at: at, userID: userID))
    }

    /// Forgets usage statistics of deleted rules, for one user or (nil) for every user. Returns whether there were any.
    @discardableResult
    public mutating func forgetRules(_ ruleIDs: some Sequence<String>, userID: UInt32? = nil) -> Bool {
        var changed = false
        for k in partitions.keys where userID == nil || userID == k {
            for id in ruleIDs where partitions[k]!.forgetRule(id) { changed = true }
        }
        return changed
    }

    // MARK: Hiding

    /// Destructive aggregation (see `UserTrafficHistory.hide`). Connection IDs are scoped by user: pass `userID` to
    /// hide within one user's partition; nil searches every partition (administrator or single-user callers).
    /// Returns the number hidden.
    @discardableResult
    public mutating func hide(connectionIDs: [String], userID: UInt32? = nil) -> Int {
        var n = 0
        for k in partitions.keys where userID == nil || userID == k { n += partitions[k]!.hide(connectionIDs: connectionIDs) }
        return n
    }

    /// The same within the partitions of `scope`.
    @discardableResult
    public mutating func hide(connectionIDs: [String], scope: UserScope) -> Int {
        var n = 0
        for user in users where scope.contains(user) { n += hide(connectionIDs: connectionIDs, userID: user) }
        return n
    }

    @discardableResult
    public mutating func hide(matching filter: ConnectionFilter, userID: UInt32? = nil) -> Int {
        var n = 0
        for k in partitions.keys where userID == nil || userID == k { n += partitions[k]!.hide(matching: filter) }
        return n
    }

    // MARK: Diagnostics

    /// Latest event time seen by any user. Queries default to this as "now".
    public var now: Int64 { watermark }
    public var connectionCount: Int { partitions.values.reduce(0) { $0 + $1.connectionCount } }
    public var hiddenCount: Int { partitions.values.reduce(0) { $0 + $1.hiddenCount } }
    /// Names the name sweep folded into "(other)", summed over users.
    public var foldedNames: UInt64 { partitions.values.reduce(0) { $0 &+ $1.foldedNames } }
    /// Destination pairs dropped at the table's cap, summed over users.
    public var evictedDestinations: UInt64 { partitions.values.reduce(0) { $0 &+ $1.destinations.evicted } }
    /// Destination pairs kept, summed over users.
    public var destinationCount: Int { partitions.values.reduce(0) { $0 + $1.destinations.entries.count } }
    /// Number of stored buckets per tier, summed over users.
    public var bucketCountsPerTier: [Int] {
        var out = Array(repeating: 0, count: configuration.tiers.count)
        for p in partitions.values { for (i, c) in p.bucketCountsPerTier.enumerated() { out[i] += c } }
        return out
    }
    public func connectionCount(scope: UserScope) -> Int { targets(scope).reduce(0) { $0 + $1.1.connectionCount } }

    // MARK: Queries

    /// The connection list for the monitor table. Hidden connections never appear.
    public func connections(
        matching filter: ConnectionFilter = ConnectionFilter(), sort: ConnectionSort = .lastSeenDescending,
        limit: Int = 500, offset: Int = 0, scope: UserScope = .all
    ) -> [ConnectionSummary] {
        guard offset >= 0, limit > 0 else { return [] }
        let want = offset > Int.max - limit ? Int.max : offset + limit
        var rows: [ConnectionSummary] = []
        for (u, p) in targets(scope) {
            var part = p.connections(matching: filter, sort: sort, limit: want, offset: 0)
            for i in part.indices { part[i].userID = u }
            rows.append(contentsOf: part)
        }
        switch sort {
        case .lastSeenDescending: rows.sort { ($0.lastSeen, $1.connectionID, $1.userID) > ($1.lastSeen, $0.connectionID, $0.userID) }
        case .totalBytesDescending:
            rows.sort {
                (Counters(bytesIn: $0.bytesIn, bytesOut: $0.bytesOut).totalBytes, $1.connectionID, $1.userID) > (
                    Counters(bytesIn: $1.bytesIn, bytesOut: $1.bytesOut).totalBytes, $0.connectionID, $0.userID
                )
            }
        case .firstSeenAscending: rows.sort { ($0.firstSeen, $0.connectionID, $0.userID) < ($1.firstSeen, $1.connectionID, $1.userID) }
        }
        return Array(rows.dropFirst(offset).prefix(limit))
    }

    /// What one connection of `userID` added per time slot (its ledger), oldest first: per second, or per stored bucket once the
    /// ledger was compacted. nil when the store holds no such connection (never seen, hidden or retired).
    public func ledger(of connectionID: String, userID: UInt32) -> [SeriesPoint]? {
        guard let c = partitions[userID]?.connections[connectionID] else { return nil }
        return c.ledger.map { SeriesPoint(start: $0.key, counters: $0.value) }.sorted { $0.start < $1.start }
    }

    public func top(
        _ kind: CounterKind, windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10,
        now: Int64? = nil, scope: UserScope = .all, keepingUnscored: Bool = false
    ) -> [RankedEntry] {
        let t = targets(scope)
        let end = now ?? watermark
        if t.count == 1 { return t[0].1.top(kind, windowSeconds: windowSeconds, metric: metric, limit: limit, now: end, keepingUnscored: keepingUnscored) }
        var merged: [String: Counters] = [:]
        for (_, p) in t {
            // Also what one user has nothing of in the measure: its connections belong to the sum another user's bytes put on the list.
            for e in p.top(kind, windowSeconds: windowSeconds, metric: metric, limit: Int.max, now: end, keepingUnscored: true) {
                merged[e.name, default: Counters()].add(e.counters)
            }
        }
        var rows = merged.map { RankedEntry(name: $0.key, counters: $0.value) }.filter {
            keepingUnscored || UserTrafficHistory.score($0.counters, metric) > 0
        }
        rows.sort {
            let a = UserTrafficHistory.score($0.counters, metric)
            let b = UserTrafficHistory.score($1.counters, metric)
            return a != b ? a > b : $0.name < $1.name
        }
        return Array(rows.prefix(max(limit, 0)))
    }
    public func topProcesses(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil, scope: UserScope = .all)
        -> [RankedEntry]
    {
        top(.process, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now, scope: scope)
    }
    public func topDomains(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil, scope: UserScope = .all)
        -> [RankedEntry]
    {
        top(.domain, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now, scope: scope)
    }
    public func topHosts(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil, scope: UserScope = .all) -> [RankedEntry]
    {
        top(.host, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now, scope: scope)
    }
    public func topRules(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil, scope: UserScope = .all) -> [RankedEntry]
    {
        top(.rule, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now, scope: scope)
    }

    /// All-time or windowed counters for one key. `name` is ignored for `.all` and `.hidden`.
    public func counters(_ kind: CounterKind, name: String = "", windowSeconds: Int64? = nil, now: Int64? = nil, scope: UserScope = .all) -> Counters {
        var sum = Counters()
        let end = now ?? watermark
        for (_, p) in targets(scope) { sum.add(p.counters(kind, name: name, windowSeconds: windowSeconds, now: end)) }
        return sum
    }

    public func timeSeries(
        _ kind: CounterKind, name: String = "", from: Int64, to: Int64, step: Int64,
        fillGaps: Bool = true, scope: UserScope = .all
    ) -> [SeriesPoint] {
        let t = targets(scope)
        if t.count == 1 { return t[0].1.timeSeries(kind, name: name, from: from, to: to, step: step, fillGaps: fillGaps) }
        var merged: [Int64: Counters] = [:]
        for (_, p) in t {
            for pt in p.timeSeries(kind, name: name, from: from, to: to, step: step, fillGaps: fillGaps) {
                merged[pt.start, default: Counters()].add(pt.counters)
            }
        }
        return merged.map { SeriesPoint(start: $0.key, counters: $0.value) }.sorted { $0.start < $1.start }
    }

    public func ruleUsage(_ ruleID: String, scope: UserScope = .all) -> RuleUsage? {
        var out: RuleUsage?
        for (_, p) in targets(scope) {
            guard let u = p.ruleUsage(ruleID) else { continue }
            out = out.map { RuleUsage(lastMatch: max($0.lastMatch, u.lastMatch), matchCount: $0.matchCount &+ u.matchCount) } ?? u
        }
        return out
    }
    public func allRuleUsage(scope: UserScope = .all) -> [String: RuleUsage] {
        var out: [String: RuleUsage] = [:]
        for (_, p) in targets(scope) {
            for (id, u) in p.allRuleUsage() {
                out[id] = out[id].map { RuleUsage(lastMatch: max($0.lastMatch, u.lastMatch), matchCount: $0.matchCount &+ u.matchCount) } ?? u
            }
        }
        return out
    }

    // MARK: Internal views of user 0's partition (white-box tests of the unchanged single-user behavior)

    static var allKey: UInt32 { UserTrafficHistory.allKey }
    var tiers: [TierBuckets] { partitions[0]?.tiers ?? [] }
    var interns: [KeyTable] { partitions[0]?.interns ?? [] }

    // MARK: Snapshot

    static let multiUserSnapshotVersion: UInt8 = 2

    func encodeSnapshot() -> [UInt8] {
        var w = ByteWriter(reserve: 1 << 16)
        w.u8(Self.multiUserSnapshotVersion)
        w.raw(storeSalt)
        w.uv(UInt64(partitions.count))
        for (u, p) in partitions.sorted(by: { $0.key < $1.key }) {
            w.uv(UInt64(u))
            w.raw(p.encodeSnapshot())
        }
        return w.bytes
    }

    /// Reads the current multi-user format and the earlier single-user format (stored as user 0).
    static func decodeSnapshot(_ bytes: [UInt8], configuration: HistoryConfiguration) throws -> TrafficHistory {
        var h = try TrafficHistory(configuration: configuration)
        guard let first = bytes.first else { throw TrafficStatsError.corrupt("empty snapshot") }
        // Only version 1 was ever written bare; 2 is this container, so no per-user version may equal it.
        if first == UserTrafficHistory.snapshotVersion {
            let p = try UserTrafficHistory.decodeSnapshot(bytes, configuration: configuration)
            h.watermark = p.watermark
            h.partitions[0] = p
            h.storeSalt = p.salt
            return h
        }
        guard first == multiUserSnapshotVersion else { throw TrafficStatsError.unsupportedVersion }
        var r = ByteReader(bytes)
        _ = try r.u8()
        let salt = try r.raw()
        guard salt.count == 16 else { throw TrafficStatsError.corrupt("salt") }
        h.storeSalt = salt
        let n = try r.count(minBytes: 2)
        guard n <= configuration.maxUsers else { throw TrafficStatsError.corrupt("user count") }
        for _ in 0..<n {
            let u = try r.uv()
            guard u <= UInt64(UInt32.max) else { throw TrafficStatsError.corrupt("user id") }
            let p = try UserTrafficHistory.decodeSnapshot(try r.raw(), configuration: configuration)
            guard h.partitions.updateValue(p, forKey: UInt32(u)) == nil else { throw TrafficStatsError.corrupt("duplicate user") }
            h.watermark = max(h.watermark, p.watermark)
        }
        guard r.atEnd else { throw TrafficStatsError.corrupt("trailing bytes") }
        for k in h.partitions.keys { h.partitions[k]!.advance(to: h.watermark) }
        return h
    }
}
