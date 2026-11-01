import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// What the Monitor window filters and shows: the preferences as settings, the filters, and every list made from the feed's connections.
@MainActor @Observable public final class MonitorScreenModel {
    public let feed: MonitorFeed
    public var writePreferences: (AppSettings.Monitor) -> Void = { _ in }
    public var filter: MonitorFilter = .all
    /// Only connections through iCloud Private Relay (the map's Private Relay pill).
    public var onlyPrivateRelay = false
    /// The world map and the places selected on it.
    public let geo: GeoMapModel
    /// Where this Mac is, for the map: a place set by hand, else the time zone.
    public let here = MyLocationProvider()
    public var search = ""
    public var pendingHide: MonitorRow?

    public init(clock: any WallClock = SystemClock()) {
        feed = MonitorFeed(clock: clock)
        geo = GeoMapModel(clock: clock)
        here.manual = { [unowned self] in self.myLocation }
    }

    // MARK: preferences
    public var readPreferences: () -> AppSettings.Monitor {
        get { feed.readPreferences }
        set { feed.readPreferences = newValue }
    }
    private func edit(_ change: (inout AppSettings.Monitor) -> Void) {
        var p = readPreferences()
        change(&p)
        writePreferences(p)
    }
    public var hierarchy: MonitorHierarchy {
        get { readPreferences().hierarchy }
        set { edit { $0.hierarchy = newValue } }
    }
    public var range: MonitorRange {
        get { readPreferences().range }
        set { edit { $0.range = newValue } }
    }
    public var userScope: MonitorUserScope {
        get { readPreferences().userScope }
        set { edit { $0.userScope = newValue } }
    }
    public var sort: MonitorSort {
        get { readPreferences().sort }
        set { edit { $0.sort = newValue } }
    }
    public var showLog: Bool {
        get { readPreferences().showLog }
        set { edit { $0.showLog = newValue } }
    }
    public var includeLocalNetwork: Bool {
        get { readPreferences().includeLocalNetwork }
        set { edit { $0.includeLocalNetwork = newValue } }
    }
    public var myLocation: AppSettings.ManualLocation? {
        get { readPreferences().myLocation }
        set { edit { $0.myLocation = newValue } }
    }

    // MARK: lists
    /// The filters that can work for the connections shown: Incoming and Outgoing need a direction, which only the local history
    /// has. A view lists these instead of `MonitorFilter.allCases`.
    public var availableFilters: [MonitorFilter] {
        let hasDirection = feed.connections.contains { $0.direction != nil }
        return MonitorFilter.allCases.filter { hasDirection || ($0 != .incoming && $0 != .outgoing) }
    }
    public var records: [MonitorConnection] {
        let all = MonitorAggregator.visible(
            feed.connections, filter: filter, search: search, range: range, includeLocal: includeLocalNetwork,
            additionalLocalRanges: readPreferences().additionalLocalRanges, now: clock.now())
        let places = geo.selectedLocations
        let placed = places.isEmpty ? all : all.filter { $0.location.map(places.contains) ?? false }
        return onlyPrivateRelay ? placed.filter(\.throughPrivateRelay) : placed
    }
    /// Connections through iCloud Private Relay in the current range and filters (the count on its pill).
    public var privateRelayCount: Int {
        MonitorAggregator.visible(
            feed.connections, filter: filter, search: search, range: range, includeLocal: includeLocalNetwork,
            additionalLocalRanges: readPreferences().additionalLocalRanges, now: clock.now()
        ).filter(\.throughPrivateRelay).count
    }
    public var rows: [MonitorRow] {
        let rs = records
        let now = clock.now()
        let start = range.seconds.map { now.addingTimeInterval(-$0) } ?? rs.map(\.firstSeen).min() ?? now.addingTimeInterval(-3600)
        return MonitorAggregator.sorted(MonitorAggregator.rows(rs, hierarchy: hierarchy, window: ActivityWindow(start: start, end: now)), by: sort)
    }
    /// Newest first, for the connection log. Limited to the rows selected, when a selection is given.
    public func logEntries(limitTo ids: Set<String>? = nil, limit: Int = 500) -> [MonitorConnection] {
        let all = records.sorted { $0.lastSeen > $1.lastSeen }
        return Array((ids.map { ids in all.filter { ids.contains($0.id) } } ?? all).prefix(limit))
    }
    /// The five most active applications in the last five minutes by traffic.
    public func topApps(now: Date, limit: Int = 5) -> [MonitorRow] {
        let recentConnections = feed.connections.filter { now.timeIntervalSince($0.lastSeen) <= 300 }
        return Array(MonitorAggregator.sorted(MonitorAggregator.rows(recentConnections, hierarchy: .process), by: .traffic).prefix(limit))
    }
    public var totals: (sent: UInt64, received: UInt64, connections: Int, denied: Int) {
        let rs = records
        return (rs.reduce(0) { $0 + $1.sent }, rs.reduce(0) { $0 + $1.received }, rs.count, rs.filter { $0.outcome == .denied }.count)
    }
    public func records(for row: MonitorRow) -> [MonitorConnection] {
        let ids = Set(row.flowIDs)
        return records.filter { ids.contains($0.id) }
    }
    /// Denied connections seen in the last five minutes, for the Control Center panel.
    public func recentlyDenied(now: Date) -> [MonitorConnection] {
        feed.connections.filter { $0.outcome == .denied && now.timeIntervalSince($0.lastSeen) <= 300 }.sorted { $0.lastSeen > $1.lastSeen }
    }

    // MARK: actions
    /// `background` is the regular poll: it runs light while no view watches, and then leaves the map alone. Explicit refreshes are full.
    public func refresh(background: Bool = false) async {
        guard !feed.busy else { return }
        await feed.refresh(background: background)
        if geo.visible, !feed.isLight(background: background) { await geo.refresh(range: range, userScope: userScope) }
    }
    /// Hide is destructive in current history. The caller confirms first via `pendingHide`.
    public func hide(_ row: MonitorRow) async {
        await feed.hide(flowIDs: row.flowIDs)
        pendingHide = nil
    }

    // MARK: forwarding for views
    public var clock: any WallClock {
        get { feed.clock }
        set { feed.clock = newValue }
    }
    public var connections: [MonitorConnection] { feed.connections }
    public var chart: [ChartPoint] { feed.chart }
    public var recent: [ChartPoint] { feed.recent }
    public var daily: DailySummary { feed.daily }
    public var hiddenConnections: UInt64 { feed.hiddenConnections }
    public var hiddenTraffic: TrafficCounter { feed.hiddenTraffic }
    public var hasData: Bool { feed.hasData }
    public var hasSource: Bool { feed.hasSource }
    public var statisticsProblem: String? { feed.statisticsProblem }
    public var status: String { feed.status }
    public var busy: Bool { feed.busy }
    public func watch() { feed.watch() }
    public func unwatch() { feed.unwatch() }
}
