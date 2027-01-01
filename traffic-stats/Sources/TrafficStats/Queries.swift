import Foundation

extension UserTrafficHistory {
    /// Latest event time seen. Queries default to this as "now".
    var now: Int64 { watermark }
    public var connectionCount: Int { connections.count }

    /// Number of stored buckets per tier (bounded by the configuration) for diagnostics and memory tests.
    public var bucketCountsPerTier: [Int] { tiers.map { $0.buckets.count } }

    func matches(_ c: Conn, _ f: ConnectionFilter) -> Bool {
        if let p = f.codeIdentity, c.codeIdentity != p { return false }
        if let h = f.hostContains, !(c.host?.localizedCaseInsensitiveContains(h) ?? false) { return false }
        if let d = f.domain, c.domain != d.lowercased() { return false }
        if let r = f.ruleID, c.ruleID != r { return false }
        if let o = f.outcome, c.outcome != o { return false }
        if let a = f.activeOnly, a != (c.closedAt < 0) { return false }
        if let s = f.seenSince, c.lastSeen < s { return false }
        if let u = f.seenUntil, c.firstSeen > u { return false }
        if let m = f.minTotalBytes, c.totals.totalBytes < m { return false }
        if let d = f.direction, c.facts.detail?.direction != d { return false }
        if let t = f.text {
            let names = [c.codeIdentity, c.host, c.address, c.domain, c.via, c.facts.detail?.assertedHostname]
            return names.contains { $0?.localizedCaseInsensitiveContains(t) ?? false }
        }
        return true
    }

    /// The connection list for the monitor table. Hidden connections never appear.
    public func connections(
        matching filter: ConnectionFilter = ConnectionFilter(), sort: ConnectionSort = .lastSeenDescending,
        limit: Int = 500, offset: Int = 0
    ) -> [ConnectionSummary] {
        var rows: [(String, Conn)] = connections.filter { matches($0.value, filter) }.map { ($0.key, $0.value) }
        switch sort {
        case .lastSeenDescending: rows.sort { ($0.1.lastSeen, $1.0) > ($1.1.lastSeen, $0.0) }
        case .totalBytesDescending: rows.sort { ($0.1.totals.totalBytes, $1.0) > ($1.1.totals.totalBytes, $0.0) }
        case .firstSeenAscending: rows.sort { ($0.1.firstSeen, $0.0) < ($1.1.firstSeen, $1.0) }
        }
        guard offset >= 0, limit > 0 else { return [] }
        return rows.dropFirst(offset).prefix(limit).map { id, c in
            ConnectionSummary(
                connectionID: id, codeIdentity: c.codeIdentity, host: c.host, domain: c.domain,
                remoteAddress: c.address, remotePort: c.port, ruleID: c.ruleID, outcome: c.outcome,
                firstSeen: c.firstSeen, lastSeen: c.lastSeen, closedAt: c.closedAt >= 0 ? c.closedAt : nil,
                bytesIn: c.totals.bytesIn, bytesOut: c.totals.bytesOut, via: c.via, detail: c.detail, report: c.report)
        }
    }

    /// Sums every bucket whose start lies in `from...to`, keyed by counter key. Each sample lives in one tier only.
    func collect(from: Int64, to: Int64) -> [UInt32: Counters] {
        var out: [UInt32: Counters] = [:]
        guard from <= to else { return out }
        for (i, spec) in configuration.tiers.enumerated() {
            let lo = -floorDiv(-from, spec.bucketSeconds)
            let hi = floorDiv(to, spec.bucketSeconds)
            guard lo <= hi else { continue }
            let t = tiers[i]
            if hi - lo + 1 <= Int64(t.buckets.count) {
                var b = lo
                while b <= hi {
                    if let d = t.buckets[b] { for (k, c) in d { out[k, default: Counters()].add(c) } }
                    b += 1
                }
            } else {
                for (b, d) in t.buckets where b >= lo && b <= hi { for (k, c) in d { out[k, default: Counters()].add(c) } }
            }
        }
        return out
    }

    static func score(_ c: Counters, _ m: RankMetric) -> UInt64 {
        switch m {
        case .totalBytes: return c.totalBytes
        case .bytesIn: return c.bytesIn
        case .bytesOut: return c.bytesOut
        case .connections: return c.connections
        }
    }

    /// Top entries of a kind over the last `windowSeconds` seconds ending at `now`, or all time when nil.
    /// Granularity: buckets are included by start time, so windows beyond a tier's retention are accurate to that
    /// tier's bucket size at the old edge.
    public func top(
        _ kind: CounterKind, windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10,
        now: Int64? = nil, keepingUnscored: Bool = false
    ) -> [RankedEntry] {
        let source: [UInt32: Counters]
        if let w = windowSeconds {
            let end = now ?? watermark
            source = collect(from: end - w + 1, to: end)
        } else {
            source = totals
        }
        var rows = source.compactMap { k, c -> RankedEntry? in
            guard Self.kindOf(k) == kind, keepingUnscored || Self.score(c, metric) > 0 else { return nil }
            return RankedEntry(name: name(of: k), counters: c)
        }
        rows.sort {
            let a = Self.score($0.counters, metric)
            let b = Self.score($1.counters, metric)
            return a != b ? a > b : $0.name < $1.name
        }
        return Array(rows.prefix(max(limit, 0)))
    }
    public func topProcesses(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil) -> [RankedEntry] {
        top(.process, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now)
    }
    public func topDomains(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil) -> [RankedEntry] {
        top(.domain, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now)
    }
    public func topHosts(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil) -> [RankedEntry] {
        top(.host, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now)
    }
    public func topRules(windowSeconds: Int64?, metric: RankMetric = .totalBytes, limit: Int = 10, now: Int64? = nil) -> [RankedEntry] {
        top(.rule, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now)
    }

    /// All-time or windowed counters for one key. `name` is ignored for `.all` and `.hidden`.
    public func counters(_ kind: CounterKind, name: String = "", windowSeconds: Int64? = nil, now: Int64? = nil) -> Counters {
        let key: UInt32
        switch kind {
        case .all: key = Self.allKey
        case .hidden: key = Self.hiddenKey
        default:
            guard let k = lookup(kind, name) else { return Counters() }
            key = k
        }
        guard let w = windowSeconds else { return totals[key] ?? Counters() }
        let end = now ?? watermark
        return collect(from: end - w + 1, to: end)[key] ?? Counters()
    }

    /// Time series for one key between `from` and `to` (inclusive), regrouped to `step` seconds. A stored bucket
    /// coarser than `step` appears whole at its own start; it is never split. Gaps are zero-filled when the
    /// result stays reasonably small.
    public func timeSeries(
        _ kind: CounterKind, name: String = "", from: Int64, to: Int64, step: Int64,
        fillGaps: Bool = true
    ) -> [SeriesPoint] {
        guard step > 0, from <= to else { return [] }
        let key: UInt32
        switch kind {
        case .all: key = Self.allKey
        case .hidden: key = Self.hiddenKey
        default:
            guard let k = lookup(kind, name) else { return [] }
            key = k
        }
        var slots: [Int64: Counters] = [:]
        for (i, spec) in configuration.tiers.enumerated() {
            let lo = -floorDiv(-from, spec.bucketSeconds)
            let hi = floorDiv(to, spec.bucketSeconds)
            guard lo <= hi else { continue }
            let t = tiers[i]
            func take(_ b: Int64) {
                if let c = t.buckets[b]?[key] { slots[floorDiv(b * spec.bucketSeconds, step) * step, default: Counters()].add(c) }
            }
            if hi - lo + 1 <= Int64(t.buckets.count) {
                var b = lo
                while b <= hi {
                    take(b)
                    b += 1
                }
            } else {
                for b in t.buckets.keys where b >= lo && b <= hi { take(b) }
            }
        }
        let first = floorDiv(from, step) * step
        let last = floorDiv(to, step) * step
        if fillGaps, (last - first) / step < 100_000 {
            var out: [SeriesPoint] = []
            var s = first
            while s <= last {
                out.append(SeriesPoint(start: s, counters: slots[s] ?? Counters()))
                s += step
            }
            return out
        }
        return slots.map { SeriesPoint(start: $0.key, counters: $0.value) }.sorted { $0.start < $1.start }
    }

    // MARK: Rule usage

    public func ruleUsage(_ ruleID: String) -> RuleUsage? { ruleStats[ruleID] }
    public func allRuleUsage() -> [String: RuleUsage] { ruleStats }
}
