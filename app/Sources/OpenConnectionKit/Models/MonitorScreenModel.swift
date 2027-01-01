import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// What the monitor's middle column shows. The map and the log replace each other; with neither, the list and the chart fill the window.
public enum MonitorCentre: Sendable { case map, log, none }

/// What the Monitor window filters and shows: the preferences as settings, the filters, and every list made from the feed's connections.
@MainActor @Observable public final class MonitorScreenModel {
    public let feed: MonitorFeed
    public var writePreferences: (AppSettings.Monitor) -> Void = { _ in }
    public var filter: MonitorFilter = .all { didSet { if filter != oldValue { narrowingChanged() } } }
    /// Only connections through iCloud Private Relay (the map's Private Relay pill).
    public var onlyPrivateRelay = false
    /// The world map and the places selected on it.
    public let geo: GeoMapModel
    /// The Map page of the main window and the Map in its own window, each as it was left.
    public var page = MonitorPageState()
    public var window = MonitorPageState()
    public var mapLook = MapLook.map
    /// Not observed: only a map that comes back on screen reads it.
    @ObservationIgnored public var camera: MapCameraMemory?
    /// Home shows its small map, which needs the places also while the Map page shows no map.
    public var mapOnHome = false
    let recentApps = RecentApps()
    /// Where this Mac is, for the map: a place set by hand, else the time zone.
    public let here = MyLocationProvider()
    public var search = "" { didSet { if search != oldValue { narrowingChanged() } } }
    public var pendingHide: MonitorRow?
    #if OPENCONNECTION_DEVELOPMENT
        /// Fills the monitor with made-up connections, for the empty state's button. Set by the composition root.
        @ObservationIgnored public var loadDemoHistory: () async -> Void = {}
    #endif

    /// The first open of a run goes back to what was shown last, the map or the log; after that the toolbar decides.
    @ObservationIgnored private var firstOpenDone = false
    @ObservationIgnored private var mapBeforeLog = true

    public init(clock: any WallClock = SystemClock()) {
        feed = MonitorFeed(clock: clock)
        geo = GeoMapModel(clock: clock)
        here.manual = { [unowned self] in self.myLocation }
        geo.narrowed = { [unowned self] in self.isNarrowed && !self.mapOnHome ? self.beforePlaces : nil }
        geo.isCut = { [unowned self] in self.listIsCut }
        feed.readNarrowing = { [unowned self] in (self.filter, self.search) }
    }
    /// A list that was cut does not hold everything it may now be narrowed to.
    private func narrowingChanged() {
        linkShowsLocal = false
        if feed.isCut { Task { await refresh() } }
    }

    // MARK: preferences
    private func edit(_ change: (inout AppSettings.Monitor) -> Void) {
        var p = feed.readPreferences()
        change(&p)
        writePreferences(p)
    }
    public var hierarchy: MonitorHierarchy {
        get { feed.readPreferences().hierarchy }
        set { edit { $0.hierarchy = newValue } }
    }
    public var range: MonitorRange {
        get { feed.readPreferences().range }
        set { edit { $0.range = newValue } }
    }
    public var userScope: MonitorUserScope {
        get { feed.readPreferences().userScope }
        set { edit { $0.userScope = newValue } }
    }
    public var sort: MonitorSort {
        get { feed.readPreferences().sort }
        set { edit { $0.sort = newValue } }
    }
    public var showLog: Bool {
        get { feed.readPreferences().showLog }
        set { edit { $0.showLog = newValue } }
    }
    public var includeLocalNetwork: Bool {
        get { linkShowsLocal || feed.readPreferences().includeLocalNetwork }
        set {
            linkShowsLocal = false
            edit { $0.includeLocalNetwork = newValue }
        }
    }
    /// What a link asks for may be on the local network. It shows for as long as the filter and the search stay as the link set them, and the
    /// switch is left as the person set it.
    var linkShowsLocal = false
    public var myLocation: AppSettings.ManualLocation? {
        get { feed.readPreferences().myLocation }
        set { edit { $0.myLocation = newValue } }
    }

    // MARK: the window
    public var centre: MonitorCentre { geo.visible ? .map : showLog ? .log : .none }
    /// The first open of a run shows the map, or the log when that was shown last. When a developer switch asks for the map
    /// (OPENCONNECTION_SHOW_MAP=1), every open shows it.
    public func prepareForOpen(switches: DevelopmentSwitches) {
        if !firstOpenDone {
            firstOpenDone = true
            geo.visible = !showLog
        }
        if let look = switches["OPENCONNECTION_MAP_STYLE"].flatMap(MapLook.init) { mapLook = look }
        if switches["OPENCONNECTION_SHOW_MAP"] == "1" {
            showLog = false
            geo.visible = true
        }
    }
    /// The log takes the map's place when turned on. Turned off again, what was there before comes back.
    public func setLogShown(_ on: Bool) {
        if on {
            if !showLog { mapBeforeLog = geo.visible }
            showLog = true
            geo.visible = false
        } else {
            showLog = false
            if mapBeforeLog { setMapShown(true) }
        }
    }
    /// The map takes the log's place when turned on, and loads.
    public func setMapShown(_ on: Bool) {
        geo.visible = on
        if on {
            showLog = false
            Task { await refresh() }
        }
    }
    /// A filter button: on, or back to all when already on.
    public func toggleFilter(_ value: MonitorFilter) { filter = filter == value ? .all : value }

    // MARK: lists
    /// The filters that can work for the connections shown: Incoming and Outgoing need a direction, which connections recorded by an old
    /// version lack. The filter in use is always one of them. A view lists these instead of `MonitorFilter.allCases`.
    public var availableFilters: [MonitorFilter] {
        let hasDirection = feed.connections.contains { $0.direction != nil }
        return MonitorFilter.allCases.filter { hasDirection || $0 == filter || ($0 != .incoming && $0 != .outgoing) }
    }
    /// What the lists depend on besides the feed: every filter and preference.
    struct Asked: Equatable {
        let preferences: AppSettings.Monitor, filter: MonitorFilter, search: String, onlyPrivateRelay: Bool
    }
    var asked: Asked { Asked(preferences: feed.readPreferences(), filter: filter, search: search, onlyPrivateRelay: onlyPrivateRelay) }
    // Several views and the map ask for the same lists while one page is laid out. Each is made once per change.
    @ObservationIgnored private let keptInRange = Kept<Asked, [MonitorConnection]>()
    @ObservationIgnored private let keptRelay = Kept<Asked, [MonitorConnection]>()
    @ObservationIgnored private let keptRecords = Kept<Asked, [MonitorConnection]>()
    @ObservationIgnored private let keptRows = Kept<Asked, [MonitorRow]>()
    @ObservationIgnored private let keptChart = Kept<Asked, [ChartPoint]>()
    @ObservationIgnored private let keptFacts = Kept<Asked, MonitorSummaryFacts>()
    /// How often each list was made. For tests.
    var timesWorkedOut: (inRange: Int, records: Int, rows: Int, chart: Int, facts: Int) {
        (keptInRange.timesWorkedOut, keptRecords.timesWorkedOut, keptRows.timesWorkedOut, keptChart.timesWorkedOut, keptFacts.timesWorkedOut)
    }

    public var records: [MonitorConnection] {
        keptRecords.value(for: asked) {
            let places = geo.selectedPlaces
            return places.isEmpty ? beforePlaces : beforePlaces.filter { $0.location.map { places.contains($0.place) } ?? false }
        }
    }
    /// The same before the places picked on the map narrow it further. The map shows these.
    private var beforePlaces: [MonitorConnection] { onlyPrivateRelay ? throughRelay : inRange }
    private var throughRelay: [MonitorConnection] { keptRelay.value(for: asked) { inRange.filter(\.throughPrivateRelay) } }
    /// What the time range, the search and the filter leave over.
    private var inRange: [MonitorConnection] {
        keptInRange.value(for: asked) {
            MonitorAggregator.visible(
                feed.connections, filter: filter, search: search, range: range, includeLocal: includeLocalNetwork,
                additionalLocalRanges: feed.readPreferences().additionalLocalRanges, now: feed.moment)
        }
    }
    /// Whether the list leaves out connections of the range. The chart and the map then show what the list shows, and not the service's sums.
    var isNarrowed: Bool {
        filter != .all || onlyPrivateRelay || !includeLocalNetwork || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Places are picked, and the list holds only the newest of their connections while the map counts all of them.
    var placeListIsCut: Bool { geo.hasSelection && !isNarrowed && listIsCut }
    /// What stands above such a list.
    var placeListNote: String? {
        guard placeListIsCut else { return nil }
        // The service reads only so many connections for the map.
        return geo.summary?.truncated == true
            ? tr("Only the newest connections are listed here. The map counts more of them, but not all.")
            : tr("Only the newest connections are listed here. The map counts all of them.")
    }
    /// The list holds only the newest connections of what is asked for. What is counted in it is then not all there is.
    var listIsCut: Bool { (isNarrowed ? feed.isNarrowedCut : feed.isCut) || feed.chart.reachesBehindConnections(feed.connections, now: feed.moment) }
    /// The bars under the list.
    public var chart: [ChartPoint] {
        guard isNarrowed || geo.hasSelection else { return feed.chart }
        return keptChart.value(for: asked) { MonitorAggregator.chart(of: records, like: feed.chart) }
    }
    /// Connections through iCloud Private Relay in the current range and filters (the count on its pill).
    public var privateRelayCount: Int { throughRelay.count }
    public var rows: [MonitorRow] {
        keptRows.value(for: asked) {
            let rs = records
            let now = feed.moment
            let start = range.seconds.map { now.addingTimeInterval(-$0) } ?? rs.map(\.firstSeen).min() ?? now.addingTimeInterval(-3600)
            return MonitorAggregator.sorted(MonitorAggregator.rows(rs, hierarchy: hierarchy, window: ActivityWindow(start: start, end: now)), by: sort)
        }
    }
    /// What the Summary inspector counts in `records`.
    var summaryFacts: MonitorSummaryFacts { keptFacts.value(for: asked) { MonitorSummaryFacts(records: records) } }
    /// Newest first, for the connection log. Limited to the rows selected, when a selection is given.
    public func logEntries(limitTo ids: Set<String>? = nil, limit: Int = 500) -> [MonitorConnection] {
        let all = records.sorted { $0.lastSeen > $1.lastSeen }
        return Array((ids.map { ids in all.filter { ids.contains($0.id) } } ?? all).prefix(limit))
    }
    /// What the title of the log counts: the entries it shows, which are the newest when there are more.
    func logSubtitle(of entries: [MonitorConnection], limitTo ids: Set<String>? = nil) -> String {
        let sites = tr("%lld sites", count: MonitorLog.domainCount(entries))
        let isCut = listIsCut || (ids.map { ids in records.count { ids.contains($0.id) } } ?? records.count) > entries.count
        return isCut ? tr("The newest %lld connections, to %@", count: entries.count, sites) : tr("%lld connections to %@", count: entries.count, sites)
    }
    /// The five most active applications in the last five minutes by traffic.
    public func topApps(now: Date, limit: Int = 5) -> [MonitorRow] {
        let recentConnections = feed.connections.filter { now.timeIntervalSince($0.lastSeen) <= TimeInterval(RecentApps.seconds) }
        let apps = MonitorAggregator.rows(recentConnections, hierarchy: .process).map(recentApps.withItsTraffic)
        return Array(MonitorAggregator.sorted(apps, by: .traffic).prefix(limit))
    }
    /// The connections behind a row of `topApps`. What the Map is narrowed to has no say in the menu bar panel.
    func recentConnections(of row: MonitorRow) -> [MonitorConnection] {
        let ids = Set(row.flowIDs)
        return feed.connections.filter { ids.contains($0.id) }
    }
    /// What the Summary inspector adds up. Of a whole range that is cut the service's sums say more than the list.
    public var totals: (sent: UInt64, received: UInt64, connections: Int, denied: Int) {
        let rs = records
        if listIsCut, !isNarrowed, !geo.hasSelection {
            return (chart.reduce(0) { $0 + $1.sent }, chart.reduce(0) { $0 + $1.received }, rs.count, chart.reduce(0) { $0 + $1.denied })
        }
        return (rs.reduce(0) { $0 + $1.sent }, rs.reduce(0) { $0 + $1.received }, rs.count, rs.filter { $0.outcome == .denied }.count)
    }
    public func records(for row: MonitorRow) -> [MonitorConnection] {
        let ids = Set(row.flowIDs)
        return records.filter { ids.contains($0.id) }
    }
    /// Denied connections seen in the last five minutes, for the menu bar panel.
    public func recentlyDenied(now: Date) -> [MonitorConnection] {
        feed.connections.filter { $0.outcome == .denied && now.timeIntervalSince($0.lastSeen) <= 300 }.sorted { $0.lastSeen > $1.lastSeen }
    }

    // MARK: actions
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// The one refresh that waits for `loading`. Whoever asks meanwhile shares it.
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// `background` is the regular poll: it runs light while no view watches, and then leaves the map alone. Explicit refreshes are full.
    /// It runs to its end although the page that asked for it was left: the next page shows the same connections, and a load that was broken off
    /// left it empty until the next poll, with "This was cancelled." below the map.
    public func refresh(background: Bool = false) async {
        guard loading != nil else { return await start(background: background) }
        // The poll leaves it to the one under way. Anyone else may want what that one is not reading: another range, other users, the map.
        if background { return }
        let next =
            waiting
            ?? Task {
                while let running = loading { await running.value }
                waiting = nil
                await start(background: false)
            }
        waiting = next
        await next.value
    }
    private func start(background: Bool) async {
        let task = Task {
            await load(background: background)
            loading = nil
        }
        loading = task
        await task.value
    }
    private func load(background: Bool) async {
        guard !feed.refreshing else { return }
        await recentApps.refresh(from: feed.trafficSource, userScope: userScope)
        await feed.refresh(background: background)
        if geo.visible || mapOnHome, !feed.isLight(background: background) {
            // Home speaks of the last day, whatever range the Map page is set to.
            await geo.refresh(range: mapOnHome ? .day : range, userScope: userScope, keepsSelection: mapOnHome)
        }
    }
    /// Hide is destructive in current history. The caller confirms first via `pendingHide`.
    public func hide(_ row: MonitorRow) async {
        await feed.hide(flowIDs: row.flowIDs)
        pendingHide = nil
    }
}
