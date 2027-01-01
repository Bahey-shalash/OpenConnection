import Foundation
import PolicyCore
import PolicyWire
import TrafficStats

/// What the monitor, the statistics and the map ask of the history. Every query is scoped to one user unless the caller has been authorized
/// for more: with the system accounts, or with everyone.
extension TrafficStatsHub {
    /// The sums of the users whose rows `connections` lists for the same arguments.
    public func top(
        userID: UInt32, includeOtherUsers: Bool = false, systemAccounts: Bool = false, _ query: TrafficTopQuery
    ) async throws -> [TrafficRank] {
        guard let kind = TrafficQueryMapping.counterKind(query.dimension), kind != .all, kind != .hidden,
            query.windowSeconds.map(TrafficQueryMapping.isValid(window:)) ?? true, (1...1000).contains(query.limit)
        else { throw ServiceError.invalidConfiguration("Invalid top-list query") }
        let (store, live) = try await settled()
        return TrafficQueryMapping.top(
            store, live: live, kind: kind, windowSeconds: query.windowSeconds, metric: TrafficQueryMapping.metric(query.metric), limit: query.limit,
            now: nowSeconds, scope: includeOtherUsers ? .all : .visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        ).map { TrafficRank(name: $0.name, totals: TrafficQueryMapping.totals($0.counters)) }
    }

    /// The sums of the users whose rows `connections` lists for the same arguments.
    public func series(
        userID: UInt32, includeOtherUsers: Bool = false, systemAccounts: Bool = false, _ query: TrafficSeriesQuery
    ) async throws -> [TrafficSeriesPoint] {
        guard let kind = TrafficQueryMapping.counterKind(query.dimension), query.name.utf8.count <= 4096, TrafficQueryMapping.isValid(series: query)
        else { throw ServiceError.invalidConfiguration("Invalid time-series query") }
        let (store, live) = try await settled()
        return TrafficQueryMapping.series(
            store, live: live, kind: kind, name: query.name, from: query.from, to: query.to, step: query.step,
            scope: includeOtherUsers ? .all : .visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        )
        .map { TrafficSeriesPoint(start: $0.start, totals: TrafficQueryMapping.totals($0.counters)) }
    }

    public func connections(userID: UInt32, _ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        try await connections(viewer: userID, includeOtherUsers: false, query)
    }

    /// Connections of the viewer, with those of the system accounts when `systemAccounts`, or of every user when `includeOtherUsers` (the
    /// caller has already decided that the viewer may see them). Rows carry their `userID`.
    public func connections(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficConnectionsQuery
    ) async throws -> [TrafficConnectionRow] {
        let filter = try TrafficQueryMapping.filter(query)
        let (store, live) = try await settled()
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = geoProvider
        return TrafficQueryMapping.connections(
            store, live: live, matching: filter, sort: TrafficQueryMapping.sort(query.sort), limit: query.limit, offset: query.offset,
            scope: includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store, live)
        ).map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) }
    }

    /// Destination pairs of the same users as `connections`: which program talked to which server, kept for good. Rows carry their `userID`
    /// and the place of their latest address.
    public func destinations(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficDestinationsQuery
    ) async throws -> [TrafficDestinationRow] {
        let filter = try TrafficQueryMapping.filter(query, now: nowSeconds)
        let (store, _) = try await settled()
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = geoProvider
        return store.destinations(
            matching: filter, sort: TrafficQueryMapping.sort(query.sort), limit: query.limit, offset: query.offset,
            scope: includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store)
        ).map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) }
    }

    /// Connections and bytes per country or place over a window, for the world map. Same user separation as `connections`. A window up
    /// to the row retention reads the connection rows, and so does one that asks for active connections only. A longer window reads the
    /// destination table: each pair seen within it counts with its whole record, at the place of its latest address.
    public func geoSummary(
        viewer: UInt32, includeOtherUsers: Bool, systemAccounts: Bool = false, _ query: TrafficGeoSummaryQuery
    ) async throws -> TrafficGeoSummary {
        let window = query.windowSeconds ?? 3600
        guard TrafficQueryMapping.isValid(window: window), (1...2_000).contains(query.limit) else {
            throw ServiceError.invalidConfiguration("Invalid geo summary query")
        }
        var builder = GeoSummaryBuilder(groupBy: query.groupBy, databaseAvailable: geoProvider != nil)
        let limit = GeoSummaryBuilder.rowLimit
        let (store, live) = try await settled()
        let scope: UserScope = includeOtherUsers ? .all : .visible(to: viewer, systemAccounts: systemAccounts, in: store, live)
        var geoCache: [String: TrafficLocation?] = [:]
        let geo = geoProvider
        let examined: Int
        if window > configuration.connectionRetentionSeconds, query.activeOnly != true {
            var filter = TrafficDestinationsQuery()
            filter.windowSeconds = window
            filter.process = query.process
            filter.outcome = query.outcome
            let pairs = store.destinations(matching: try TrafficQueryMapping.filter(filter, now: nowSeconds), limit: limit, scope: scope)
            builder.add(
                pairs.map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) }
                    .map { TrafficQueryMapping.share(of: $0, with: query.outcome) })
            examined = pairs.count
        } else {
            var filter = TrafficConnectionsQuery()
            filter.process = query.process
            filter.outcome = query.outcome
            filter.activeOnly = query.activeOnly
            filter.seenSince = nowSeconds - window
            let rows = TrafficQueryMapping.connections(
                store, live: live, matching: try TrafficQueryMapping.filter(filter), sort: .lastSeenDescending, limit: limit, offset: 0, scope: scope)
            builder.add(rows.map { TrafficQueryMapping.row($0, location: GeoSummaryBuilder.location(for: $0.remoteAddress, using: geo, cache: &geoCache)) })
            examined = rows.count
        }
        return builder.summary(windowSeconds: window, limit: query.limit, truncated: examined == limit, geo: geo)
    }

    public func overview(userID: UInt32, systemAccounts: Bool = false) async throws -> TrafficOverview {
        let (store, live) = try await settled()
        let scope = UserScope.visible(to: userID, systemAccounts: systemAccounts, in: store, live)
        var active = ConnectionFilter()
        active.activeOnly = true
        let open = TrafficQueryMapping.connections(store, live: live, matching: active, sort: .lastSeenDescending, limit: 50_000, offset: 0, scope: scope)
        return TrafficOverview(
            all: TrafficQueryMapping.totals(TrafficQueryMapping.counters(store, live: live, kind: .all, scope: scope)),
            hidden: TrafficQueryMapping.totals(TrafficQueryMapping.counters(store, live: live, kind: .hidden, scope: scope)),
            activeConnections: open.count, watermark: max(store.now, live?.now ?? 0))
    }

    /// Usage of every rule: the latest match and the count. `userID` limits it to one user, with the system accounts when `systemAccounts`;
    /// nil is the merged view of everyone (rules are system wide).
    public func ruleUsage(userID: UInt32? = nil, systemAccounts: Bool = false) async throws -> [RuleUsageEntry] {
        let (store, _) = try await settled()
        let usage = store.allRuleUsage(scope: userID.map { .visible(to: $0, systemAccounts: systemAccounts, in: store) } ?? .all)
        return usage.map { RuleUsageEntry(ruleID: $0.key, lastMatch: $0.value.lastMatch, matchCount: $0.value.matchCount) }.sorted { $0.ruleID < $1.ruleID }
    }

    /// The caller's connection history in the shape of the legacy `history` reply (`HistorySnapshotProjection`).
    public func historySnapshot(userID: UInt32, systemAccounts: Bool = false) async throws -> UserHistorySnapshot {
        let (store, live) = try await settled()
        return HistorySnapshotProjection.snapshot(
            userID: userID, scope: .visible(to: userID, systemAccounts: systemAccounts, in: store, live), store: store, live: live,
            now: max(nowSeconds, store.now))
    }
}
