import Foundation
import PolicyWire
import TrafficStats

/// The pure half of the statistics queries (SRP-SVC-09): the wire queries as the store's kinds, filters and sorts, the store's
/// answers as wire rows, and the persistent store's answers merged with the live store's while the recording switch is off.
///
/// While recording is off, both stores see every connection's `all` counts (the persistent one as nameless counts), so `all` and
/// the rule usage are read from the persistent store alone; every other key and the rows are summed or listed from both.
enum TrafficQueryMapping {
    static func counterKind(_ dimension: TrafficDimension) -> CounterKind? {
        switch dimension {
        case .all: .all
        case .process: .process
        case .host: .host
        case .domain: .domain
        case .rule: .rule
        case .hidden: .hidden
        }
    }

    static func metric(_ metric: TrafficMetric) -> RankMetric {
        switch metric {
        case .totalBytes: .totalBytes
        case .bytesIn: .bytesIn
        case .bytesOut: .bytesOut
        case .connections: .connections
        }
    }

    static func totals(_ counters: Counters) -> TrafficTotals {
        TrafficTotals(
            bytesIn: counters.bytesIn, bytesOut: counters.bytesOut, connections: counters.connections, allowed: counters.allowed, denied: counters.denied)
    }

    /// The store's filter for a connection query, after its bounds are checked.
    static func filter(_ query: TrafficConnectionsQuery) throws -> ConnectionFilter {
        var filter = ConnectionFilter()
        filter.codeIdentity = query.process
        filter.hostContains = query.hostContains
        filter.domain = query.domain
        filter.ruleID = query.ruleID
        filter.activeOnly = query.activeOnly
        filter.seenSince = query.seenSince
        filter.seenUntil = query.seenUntil
        filter.minTotalBytes = query.minTotalBytes
        filter.text = query.text
        filter.direction = query.direction.map { $0 == .incoming ? .incoming : .outgoing }
        switch query.outcome {
        case nil: break
        case .allowed: filter.outcome = .allowed
        case .denied: filter.outcome = .denied
        default: throw ServiceError.invalidConfiguration("Unknown outcome filter")
        }
        guard (1...1000).contains(query.limit), query.offset >= 0, query.offset <= 1_000_000 else {
            throw ServiceError.invalidConfiguration("Invalid connection query")
        }
        return filter
    }

    static func sort(_ sort: TrafficConnectionsQuery.Sort) -> ConnectionSort {
        switch sort {
        case .lastSeenDescending: .lastSeenDescending
        case .totalBytesDescending: .totalBytesDescending
        case .firstSeenAscending: .firstSeenAscending
        }
    }

    /// Whether `seconds` is a window of a statistics query: at least one second and at most `TrafficWindow.maximumSeconds`.
    static func isValid(window seconds: Int64) -> Bool { (1...TrafficWindow.maximumSeconds).contains(seconds) }

    /// Whether a series runs forward between two times a clock can show, in at most 100,000 steps. The ends are checked first: the length
    /// of a range between any two numbers does not fit in one.
    static func isValid(series query: TrafficSeriesQuery) -> Bool {
        let times = -TrafficWindow.maximumSeconds...TrafficWindow.maximumSeconds
        guard times.contains(query.from), times.contains(query.to), isValid(window: query.step), query.from <= query.to else { return false }
        return (query.to - query.from) / query.step <= 100_000
    }

    /// The store's filter for a destination query, after its bounds are checked. A window selects the pairs last seen within it.
    static func filter(_ query: TrafficDestinationsQuery, now: Int64) throws -> DestinationFilter {
        var filter = DestinationFilter()
        filter.codeIdentity = query.process
        filter.hostContains = query.hostContains
        switch query.outcome {
        case nil: break
        case .allowed: filter.outcome = .allowed
        case .denied: filter.outcome = .denied
        default: throw ServiceError.invalidConfiguration("Unknown outcome filter")
        }
        guard query.windowSeconds.map(isValid(window:)) ?? true, (1...1000).contains(query.limit), (0...1_000_000).contains(query.offset) else {
            throw ServiceError.invalidConfiguration("Invalid destination query")
        }
        filter.seenSince = query.windowSeconds.map { now - $0 }
        return filter
    }

    static func sort(_ sort: TrafficDestinationsQuery.Sort) -> DestinationSort {
        switch sort {
        case .lastSeenDescending: .lastSeenDescending
        case .totalBytesDescending: .totalBytesDescending
        case .connectionsDescending: .connectionsDescending
        case .firstSeenAscending: .firstSeenAscending
        }
    }

    static func row(_ row: DestinationSummary, location: TrafficLocation?) -> TrafficDestinationRow {
        TrafficDestinationRow(
            process: row.codeIdentity, host: row.host, firstSeen: row.firstSeen, lastSeen: row.lastSeen, connections: row.connections, allowed: row.allowed,
            denied: row.denied, bytesIn: row.bytesIn, bytesOut: row.bytesOut, ruleID: row.ruleID, remoteAddress: row.remoteAddress, userID: row.userID,
            location: location)
    }

    /// A pair matches an outcome when one of its connections had it. Only that many of them belong to a count of that outcome, and a
    /// refused connection moved no bytes.
    static func share(of pair: TrafficDestinationRow, with outcome: TrafficOutcome?) -> TrafficDestinationRow {
        var share = pair
        if outcome == .allowed {
            (share.connections, share.denied) = (pair.allowed, 0)
        } else if outcome == .denied {
            (share.connections, share.allowed, share.bytesIn, share.bytesOut) = (pair.denied, 0, 0, 0)
        }
        return share
    }

    static func row(_ row: ConnectionSummary, location: TrafficLocation?) -> TrafficConnectionRow {
        var mapped = TrafficConnectionRow(
            connectionID: row.connectionID, process: row.codeIdentity, host: row.host, domain: row.domain, remoteAddress: row.remoteAddress,
            remotePort: row.remotePort, ruleID: row.ruleID, outcome: row.outcome == .allowed ? .allowed : row.outcome == .denied ? .denied : .unrecorded,
            firstSeen: row.firstSeen, lastSeen: row.lastSeen, closedAt: row.closedAt, bytesIn: row.bytesIn, bytesOut: row.bytesOut, userID: row.userID,
            location: location, via: row.via, direction: row.detail.map { HistoryDirection($0.direction) },
            transport: row.detail.map { HistoryTransport($0.transport) })
        // Without a name of its own a connection's host is its address.
        if row.host == nil || row.host == row.remoteAddress, row.detail?.verifiedHostnames.isEmpty == true,
            row.detail?.assertedHostname != row.remoteAddress
        {
            mapped.reportedHost = row.detail?.assertedHostname
        }
        return mapped
    }

    // MARK: the persistent store with the live one

    static func top(
        _ store: TrafficHistory, live: TrafficHistory?, kind: CounterKind, windowSeconds: Int64?, metric: RankMetric, limit: Int, now: Int64, scope: UserScope
    ) -> [RankedEntry] {
        guard let live else { return store.top(kind, windowSeconds: windowSeconds, metric: metric, limit: limit, now: now, scope: scope) }
        var merged: [String: Counters] = [:]
        for history in [store, live] {
            for entry in history.top(kind, windowSeconds: windowSeconds, metric: metric, limit: Int.max, now: now, scope: scope, keepingUnscored: true) {
                merged[entry.name, default: Counters()].add(entry.counters)
            }
        }
        let ranked = merged.map { RankedEntry(name: $0.key, counters: $0.value) }.filter { score($0.counters, metric) > 0 }.sorted {
            let (a, b) = (score($0.counters, metric), score($1.counters, metric))
            return a != b ? a > b : $0.name < $1.name
        }
        return Array(ranked.prefix(limit))
    }

    static func series(
        _ store: TrafficHistory, live: TrafficHistory?, kind: CounterKind, name: String, from: Int64, to: Int64, step: Int64, fillGaps: Bool = true,
        scope: UserScope
    ) -> [SeriesPoint] {
        let persisted = store.timeSeries(kind, name: name, from: from, to: to, step: step, fillGaps: fillGaps, scope: scope)
        guard let live, kind != .all else { return persisted }
        var merged = Dictionary(persisted.map { ($0.start, $0.counters) }, uniquingKeysWith: { $0.adding($1) })
        for point in live.timeSeries(kind, name: name, from: from, to: to, step: step, fillGaps: fillGaps, scope: scope) {
            merged[point.start, default: Counters()].add(point.counters)
        }
        return merged.map { SeriesPoint(start: $0.key, counters: $0.value) }.sorted { $0.start < $1.start }
    }

    static func counters(_ store: TrafficHistory, live: TrafficHistory?, kind: CounterKind, scope: UserScope) -> Counters {
        var sum = store.counters(kind, scope: scope)
        if let live, kind != .all { sum.add(live.counters(kind, scope: scope)) }
        return sum
    }

    static func connections(
        _ store: TrafficHistory, live: TrafficHistory?, matching filter: ConnectionFilter, sort: ConnectionSort, limit: Int, offset: Int, scope: UserScope
    ) -> [ConnectionSummary] {
        guard let live else { return store.connections(matching: filter, sort: sort, limit: limit, offset: offset, scope: scope) }
        let want = offset > Int.max - limit ? Int.max : offset + limit
        let current = live.connections(matching: filter, sort: sort, limit: want, scope: scope)
        // A connection from before the switch that a restarted service was told of again is in both stores. As many more are read as may fall together.
        let more = want > Int.max - current.count ? Int.max : want + current.count
        let earlier = store.connections(matching: filter, sort: sort, limit: more, scope: scope)
        var rows = Dictionary(earlier.map { (ConnectionKey(userID: $0.userID, id: $0.connectionID), $0) }, uniquingKeysWith: { first, _ in first })
        for row in current { rows[ConnectionKey(userID: row.userID, id: row.connectionID), default: row].goOn(with: row) }
        return Array(rows.values.sorted { ordered($0, $1, by: sort) }.dropFirst(offset).prefix(limit))
    }
    private struct ConnectionKey: Hashable {
        let userID: UInt32
        let id: String
    }

    /// The store's own order of connection rows (`TrafficHistory.connections`).
    private static func ordered(_ a: ConnectionSummary, _ b: ConnectionSummary, by sort: ConnectionSort) -> Bool {
        switch sort {
        case .lastSeenDescending: (a.lastSeen, b.connectionID, b.userID) > (b.lastSeen, a.connectionID, a.userID)
        case .totalBytesDescending:
            (Counters(bytesIn: a.bytesIn, bytesOut: a.bytesOut).totalBytes, b.connectionID, b.userID)
                > (Counters(bytesIn: b.bytesIn, bytesOut: b.bytesOut).totalBytes, a.connectionID, a.userID)
        case .firstSeenAscending: (a.firstSeen, a.connectionID, a.userID) < (b.firstSeen, b.connectionID, b.userID)
        }
    }

    private static func score(_ c: Counters, _ metric: RankMetric) -> UInt64 {
        switch metric {
        case .totalBytes: c.totalBytes
        case .bytesIn: c.bytesIn
        case .bytesOut: c.bytesOut
        case .connections: c.connections
        }
    }
}

extension Counters {
    /// The sum of two counters, saturating.
    fileprivate func adding(_ other: Counters) -> Counters {
        var sum = self
        sum.add(other)
        return sum
    }
}

extension ConnectionSummary {
    /// Takes in what a later row of the same connection says; the row itself changes nothing.
    fileprivate mutating func goOn(with later: ConnectionSummary) {
        guard later != self else { return }
        var row = later
        row.firstSeen = min(firstSeen, later.firstSeen)
        row.lastSeen = max(lastSeen, later.lastSeen)
        let traffic = Counters(bytesIn: bytesIn, bytesOut: bytesOut).adding(Counters(bytesIn: later.bytesIn, bytesOut: later.bytesOut))
        (row.bytesIn, row.bytesOut) = (traffic.bytesIn, traffic.bytesOut)
        row.report = later.report ?? report
        self = row
    }
}
