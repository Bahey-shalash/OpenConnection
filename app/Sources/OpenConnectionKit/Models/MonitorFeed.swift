import AgentClient
import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// What the monitor knows, with no view in sight: it decides when to fetch, fetches from the service (or the demonstration history), and
/// keeps the connections, charts and day totals. Views read it through `MonitorScreenModel`.
@MainActor @Observable public final class MonitorFeed {
    /// Local history store (demonstration and tests).
    public var source: (any HistorySource)?
    /// The policy service's statistics. When set it is used instead of `source`.
    public var trafficSource: (any TrafficSource)? {
        didSet {
            lastDenials = nil
            seenPrograms.forget()
        }
    }
    public private(set) var connections: [MonitorConnection] = []
    /// What was blocked in the last 24 hours, the newest of each app and place, newest first. Asked for by itself: on a busy day the blocked ones
    /// are not among the newest connections, and the pages would say that nothing was blocked.
    public private(set) var denials: [MonitorConnection] = []
    public private(set) var chart: [ChartPoint] = []
    public private(set) var hiddenConnections: UInt64 = 0
    public private(set) var hiddenTraffic = TrafficCounter()
    public private(set) var hasData = false
    /// Set when the service reports that its statistics are paused (rollback detected) or unavailable.
    public private(set) var statisticsProblem: String?
    public private(set) var status = tr("Not connected to the background service.")
    /// The status says only that the numbers arrived, so the window leaves the line out.
    public private(set) var statusIsRoutine = false
    /// The time that lists limited to a time range are made for. It moves on in steps that can be seen in such a list and not with every
    /// poll, so that a list of the same connections is made again, and drawn again, only now and then.
    public private(set) var moment: Date
    /// A refresh or a change the user asked for is under way.
    public private(set) var busy = false
    /// The regular poll is under way. Not observed: it starts and ends every few seconds, and each time every view that reads `busy` (the
    /// monitor with its map) would be laid out again for nothing.
    @ObservationIgnored private var polling = false
    /// Counts the hides and erasures. What was asked for before one may still hold what it took away, and is thrown away.
    @ObservationIgnored private var hides = 0
    var refreshing: Bool { busy || polling }
    /// The last five minutes for the Control Center chart: sent above the axis, received below, denied marked.
    public private(set) var recent: [ChartPoint] = []
    /// Totals for the last 24 hours, for the Control Center widgets.
    public private(set) var daily = DailySummary()
    public var clock: any WallClock { didSet { moment = clock.now() } }
    /// Display preferences live in `AppSettings.Monitor`, so the Monitor pane in Settings and the window stay one state. What a fetch asks
    /// the service for depends on them.
    public var readPreferences: () -> AppSettings.Monitor = { AppSettings.Monitor() }
    /// The Map's filter and search, which leave only part of the list on screen.
    var readNarrowing: () -> (filter: MonitorFilter, search: String) = { (.all, "") }
    /// Which rules belong to blocklists, so blocked connections can be counted apart from other denials.
    var listedRules: () -> ListedRules = { ListedRules() }
    /// Receives rule IDs that decided connections (local history only; the service counts usage itself).
    public var onRuleUse: (([String: Date]) -> Void)?
    /// Called with every fetched connection, for rule actions such as notifications and sounds.
    public var onConnections: (([MonitorConnection]) -> Void)?
    @ObservationIgnored let seenPrograms = SeenProgramReader()
    #if OPENCONNECTION_DEVELOPMENT
        /// Demonstration only: gives history connections a location, since the local history store has none.
        public var locate: ((String) -> TrafficLocation?)?
    #endif
    /// Views that show live connection details (the monitor, the destinations list, the menu bar panel). While none is open the app runs
    /// light: the five-minute series only when the menu bar item draws the speed, and once every `idleFullRefresh` seconds the connections
    /// that were active since (for the destinations log, rule notifications and the red shield). The charts and totals wait for a view.
    public private(set) var watchers = 0
    /// Called when the first watching view appears, which needs numbers now and not at the next slow poll.
    var onWatch: (() -> Void)?
    public var idleFullRefresh: TimeInterval = 30
    /// Whether the menu bar item shows the speed.
    var showsRate: () -> Bool = { true }
    /// Seconds between two readings of the speed for the menu bar item: half a bucket of its series.
    static let rateInterval: TimeInterval = 5
    private var lastFull = Date.distantPast
    /// When the connections were last read, by a full or a light refresh.
    private(set) var connectionsReadAt: Date? { didSet { connectionsReadBefore = oldValue } }
    /// When they were read the time before that. What happened since then is new to the app.
    private(set) var connectionsReadBefore: Date?
    private var lastScheduled = Date.distantPast
    private static let pollSeconds: TimeInterval = 2
    static let mostConnections = 1000
    /// There are more connections in the range than were fetched.
    var isCut: Bool { trafficSource != nil && connections.count >= Self.mostConnections }
    /// What the Map is narrowed to has more of them, too.
    @ObservationIgnored private(set) var isNarrowedCut = false
    private static let blockedPageSize = 1000
    private static let blockedMaxPages = 10
    /// What the day's denials were last read for. The service is asked for them again only after a new one, or when some may have grown older
    /// than a day: on a Mac that blocks a lot they are thousands of rows, too many for every poll.
    private struct DenialsBasis: Equatable {
        let lists: [String: Int], scope: MonitorUserScope, deniedInADay: Int, deniedInList: Int, newestDenial: Date?
    }
    private typealias DayDenials = (newest: [MonitorConnection], byLists: Int)
    @ObservationIgnored private var lastDenials: (basis: DenialsBasis, answer: DayDenials, at: Date)?
    private static let longestDenialsAge: TimeInterval = 60

    public init(clock: any WallClock) {
        self.clock = clock
        moment = clock.now()
    }
    /// Sets the line under the list. Both properties are written once: a routine line that was not routine for an instant had the whole
    /// monitor laid out again with every poll.
    private func say(_ text: String, isRoutine: Bool = false) {
        status = text
        statusIsRoutine = isRoutine
    }
    /// A list with something new in it is a list of now.
    private func take(_ new: [MonitorConnection]) {
        guard new != connections else { return }
        moment = clock.now()
        connections = new
    }
    /// A hundredth of the range or so, at least a poll and at most a minute.
    private func moveOn() {
        let now = clock.now()
        let step = readPreferences().range.seconds.map { min(60, max(Self.pollSeconds, $0 / 120)) } ?? 60
        if abs(now.timeIntervalSince(moment)) >= step { moment = now }
    }
    public var hasSource: Bool { trafficSource != nil || source != nil }
    public func watch() {
        watchers += 1
        lastFull = .distantPast
        guard watchers == 1 else { return }
        lastScheduled = .distantPast
        onWatch?()
    }
    public func unwatch() { watchers = max(0, watchers - 1) }

    /// The poll runs every two seconds; the Monitor refreshes at the interval of Settings > Monitor ("Refresh every N seconds"),
    /// rounded to the poll. The first call is always due.
    func scheduledRefreshIsDue() -> Bool {
        let now = clock.now()
        let interval = TimeInterval(max(1, readPreferences().refreshSeconds))
        guard abs(now.timeIntervalSince(lastScheduled)) >= interval - Self.pollSeconds / 2 else { return false }
        lastScheduled = now
        return true
    }
    /// True when a background refresh leaves what only a watching view needs.
    func isLight(background: Bool) -> Bool { background && watchers == 0 }

    /// `background` is the regular poll: it runs light while no view watches. Explicit refreshes are full.
    func refresh(background: Bool) async {
        guard !refreshing else { return }
        if background { polling = true } else { busy = true }
        defer { if background { polling = false } else { busy = false } }
        if !isLight(background: background) { moveOn() }
        if let trafficSource {
            await refresh(traffic: trafficSource, light: isLight(background: background))
        } else if let source {
            await refresh(history: source)
        }
    }

    private func refresh(traffic: any TrafficSource, light: Bool) async {
        let now = clock.now()
        if light { return await refreshLight(traffic: traffic, now: now) }
        lastFull = now
        let preferences = readPreferences()
        let before = hides
        do {
            let query = PickedConnections.query(preferences, since: preferences.range.seconds.map { now.addingTimeInterval(-$0) })
            async let rows = traffic.connections(query)
            async let overview = traffic.overview()
            async let series = traffic.series(MonitorAggregator.seriesQuery(range: preferences.range, now: now, userScope: preferences.userScope))
            async let recentSeries = traffic.series(MonitorAggregator.seriesQuery(range: .fiveMinutes, now: now, userScope: preferences.userScope))
            async let daySeries = traffic.series(MonitorAggregator.seriesQuery(range: .day, now: now, userScope: preferences.userScope))
            let (r, o, s, rs, ds) = try await (rows, overview, series, recentSeries, daySeries)
            let older = try await PickedConnections.behindTheCut(r, like: query, narrowing: readNarrowing(), from: traffic)
            guard before == hides else { return }
            isNarrowedCut = !older.isAll
            await adopt(rows: r, older: older.rows, overview: o, series: s, recent: rs, day: ds, from: traffic, now: now, mayReuse: !busy)
            // Last, so that no row waits for it.
            if let revision = o.seenPrograms { await seenPrograms.read(revision, from: traffic) }
        } catch {
            recent = []
            failed(error)
        }
    }
    private func failed(_ error: any Error) {
        say(tr("The statistics could not be read. %@", errorText(error)))
        if case AgentClientError.service(let reply) = error, reply.failure?.isStatistics == true { statisticsProblem = errorText(error) }
    }
    /// What the app needs with no view watching.
    private func refreshLight(traffic: any TrafficSource, now: Date) async {
        if showsRate() {
            // Without an answer the speed is not known. The last one must not stand still for the one of now.
            let query = MonitorAggregator.seriesQuery(range: .fiveMinutes, now: now, userScope: readPreferences().userScope)
            recent = (try? await traffic.series(query)).map(MonitorAggregator.chart) ?? []
        }
        guard !hasData || abs(now.timeIntervalSince(lastFull)) >= idleFullRefresh else { return }
        lastFull = now
        moveOn()
        let preferences = readPreferences()
        // The first reading catches up on the time before the app ran. A later one goes back far enough to miss nothing.
        let since =
            connectionsReadAt.map { min($0, now.addingTimeInterval(-Self.panelSeconds)) } ?? preferences.range.seconds.map { now.addingTimeInterval(-$0) }
        let before = hides
        do {
            let list = try await traffic.connections(PickedConnections.query(preferences, since: since)).map(MonitorConnection.init(traffic:))
            guard before == hides else { return }
            connectionsReadAt = now
            onConnections?(list)
            take(PickedConnections.forPanel(list, before: connections, now: now))
            fetched()
        } catch { failed(error) }
    }
    fileprivate static let panelSeconds: TimeInterval = 300
    /// The history was erased: nothing that was read before stays, and the next refresh reads everything.
    func forget() {
        hides += 1
        (connections, denials, chart, recent) = ([], [], [], [])
        (daily, hiddenConnections, hiddenTraffic) = (DailySummary(), 0, TrafficCounter())
        (lastDenials, lastFull, moment) = (nil, .distantPast, clock.now())
    }
    /// No window is open: lets go of the rows and charts the pages showed. They are fetched again when one opens.
    func rest() {
        connections = PickedConnections.forPanel(connections, now: clock.now())
        chart = []
        lastDenials = nil
    }
    /// A full fetch came back: fills everything the views read from it.
    private func adopt(
        rows: [TrafficConnectionRow], older: [TrafficConnectionRow], overview: TrafficOverview, series: [TrafficSeriesPoint],
        recent recentSeries: [TrafficSeriesPoint], day daySeries: [TrafficSeriesPoint], from traffic: any TrafficSource, now: Date, mayReuse: Bool
    ) async {
        recent = MonitorAggregator.chart(recentSeries)
        var day = DailySummary()
        for p in daySeries {
            day.sent += p.totals.bytesOut
            day.received += p.totals.bytesIn
            day.denied += Int(p.totals.denied)
        }
        let newest = rows.map(MonitorConnection.init(traffic:))
        take(older.isEmpty ? newest : (newest + older.map(MonitorConnection.init(traffic:))).sorted { $0.lastSeen > $1.lastSeen })
        connectionsReadAt = now
        // Only the newest: what was fetched for the page's sake is no news.
        onConnections?(newest)
        // Written once: a day without its blocked count first would be two changes for the views, even with the same numbers as before.
        let before = hides
        let blocked = await dayDenials(from: traffic, deniedInADay: day.denied, now: now, mayReuse: mayReuse)
        // Hidden while the blocked ones were being read: what they are and what was kept of them go.
        guard before == hides else { return lastDenials = nil }
        day.blocked = blocked?.byLists ?? blockedCount(now: now)
        denials = blocked?.newest ?? PickedConnections.newestOfEachPlace(connections, since: now.addingTimeInterval(-86_400))
        daily = day
        chart = MonitorAggregator.chart(series)
        hiddenTraffic = TrafficCounter(sent: overview.hidden.bytesOut, received: overview.hidden.bytesIn)
        hiddenConnections = overview.hidden.connections
        fetched()
    }
    private func fetched() {
        hasData = true
        statisticsProblem = nil
        say(
            readPreferences().userScope == .all
                ? tr("Connections of all users, as they happened. Rules you changed since then are not applied to them.")
                : tr("Your connections, as they happened. Rules you changed since then are not applied to them."), isRoutine: true)
    }
    private func refresh(history source: any HistorySource) async {
        do {
            let s = try await source.fetchHistory()
            apply(s)
            say(tr("Shows what happened at the time. Rules you changed since then are not applied to it."))
            var used: [String: Date] = [:]
            for c in connections { if let id = c.ruleID { used[id] = max(used[id] ?? .distantPast, c.lastSeen) } }
            if !used.isEmpty { onRuleUse?(used) }
        } catch { say(tr("The history could not be read. %@", errorText(error))) }
    }
    private func apply(_ s: UserHistorySnapshot) {
        let fetched = s.connections.map(MonitorConnection.init(history:))
        #if OPENCONNECTION_DEVELOPMENT
            take(
                fetched.map {
                    var c = $0
                    c.location = locate?(c.remoteAddress)
                    return c
                })
        #else
            take(fetched)
        #endif
        onConnections?(connections)
        denials = PickedConnections.newestOfEachPlace(connections, since: clock.now().addingTimeInterval(-86_400))
        let range = readPreferences().range
        chart = MonitorAggregator.chart(s, range: range, now: clock.now())
        recent = MonitorAggregator.chart(s, range: .fiveMinutes, now: clock.now())
        var day = DailySummary()
        for p in MonitorAggregator.chart(s, range: .day, now: clock.now()) {
            day.sent += p.sent
            day.received += p.received
            day.denied += p.denied
        }
        day.denied = max(day.denied, connections.filter { $0.outcome == .denied && clock.now().timeIntervalSince($0.lastSeen) <= 86_400 }.count)
        day.blocked = blockedCount(now: clock.now())
        daily = day
        hiddenConnections = s.hiddenConnections
        hiddenTraffic = s.hiddenTraffic
        hasData = true
    }

    /// Denied connections of the last 24 hours decided by a blocklist rule.
    func blockedCount(now: Date) -> Int {
        let denied = connections.filter { $0.outcome == .denied && now.timeIntervalSince($0.lastSeen) <= 86_400 }
        let listed = listedRules().among(Set(denied.compactMap(\.ruleID)))
        return denied.filter { $0.ruleID.map(listed.contains) ?? false }.count
    }
    /// The day's denials as the service lists them, so the Monitor range and its row limit do not shrink them: the newest of each app and place,
    /// and how many of all a blocklist decided. An app that tries one blocked place all day fills whole pages, so they are read on for the others;
    /// without a blocklist to count for only until there are enough to show. nil when the service does not answer.
    private func dayDenials(from traffic: any TrafficSource, deniedInADay: Int, now: Date, mayReuse: Bool) async -> DayDenials? {
        let rules = listedRules()
        // Asked for only when there is something to list: the totals already say whether anything was blocked.
        guard deniedInADay > 0 || !rules.counts.isEmpty else { return ([], 0) }
        let listed = connections.lazy.filter { $0.outcome == .denied }
        let basis = DenialsBasis(
            lists: rules.counts, scope: readPreferences().userScope, deniedInADay: deniedInADay, deniedInList: listed.count,
            newestDenial: listed.map(\.lastSeen).max())
        if mayReuse, let lastDenials, lastDenials.basis == basis, abs(now.timeIntervalSince(lastDenials.at)) < Self.longestDenialsAge {
            return lastDenials.answer
        }
        let since = Int64(now.timeIntervalSince1970 - 86_400)
        var query = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: Self.blockedPageSize)
        query.outcome = .denied
        query.seenSince = since
        if readPreferences().userScope == .all { query.includeOtherUsers = true }
        var seen = Set<String>()
        var newest: [MonitorConnection] = []
        var count = 0
        for page in 0..<(rules.counts.isEmpty ? 3 : Self.blockedMaxPages) {
            query.offset = page * Self.blockedPageSize
            guard let rows = try? await traffic.connections(query) else { return nil }
            let fresh = rows.filter { seen.insert($0.connectionID).inserted }
            newest = PickedConnections.newestOfEachPlace(newest + fresh.map(MonitorConnection.init(traffic:)), since: now.addingTimeInterval(-86_400))
            let denied = fresh.filter { $0.outcome == .denied && $0.lastSeen >= since }
            let listed = rules.among(Set(denied.compactMap(\.ruleID)))
            count += denied.filter { $0.ruleID.map(listed.contains) ?? false }.count
            if rows.count < Self.blockedPageSize || fresh.isEmpty || rules.counts.isEmpty && newest.count >= PickedConnections.shownDenials { break }
        }
        let answer = (newest, count)
        lastDenials = (basis, answer, now)
        return answer
    }
    /// Hide is destructive in current history. The caller confirms first.
    func hide(flowIDs: [String]) async {
        busy = true
        defer { busy = false }
        hides += 1
        do {
            if let trafficSource {
                let r = try await trafficSource.hide(flowIDs: flowIDs)
                await refresh(traffic: trafficSource, light: false)
                say(tr("Identifying details for %lld connections were removed from the service's statistics.", count: r.hiddenInTraffic))
            } else if let source {
                for id in flowIDs { try await source.hide(flowID: id) }
                apply(try await source.fetchHistory())
                say(tr("Identifying details for %lld connections were removed from current history and aggregated.", count: flowIDs.count))
            } else {
                say(tr("Not connected."))
            }
        } catch {
            say(tr("This may not have been hidden. Refresh before you try again. (%@)", errorText(error)))
            if let source, trafficSource == nil, let s = try? await source.fetchHistory() { apply(s) }
        }
    }
}

/// Which connections are asked for or kept besides the newest ones.
@MainActor private enum PickedConnections {
    /// As many as the longest list of them on a page has.
    static let shownDenials = 8
    private static let mostDenials = 50, panelBlocked = 20
    /// What the menu bar panel shows the moment it opens: who talked in the last five minutes and what was blocked last.
    static func forPanel(_ list: [MonitorConnection], before: [MonitorConnection] = [], now: Date) -> [MonitorConnection] {
        let known = Set(list.map(\.id))
        let all = (list + before.filter { !known.contains($0.id) }).sorted { $0.lastSeen > $1.lastSeen }
        let blocked = Set(all.filter { $0.outcome == .denied }.prefix(panelBlocked).map(\.id))
        return all.filter { now.timeIntervalSince($0.lastSeen) <= MonitorFeed.panelSeconds || blocked.contains($0.id) }
    }
    static func query(_ preferences: AppSettings.Monitor, since: Date?) -> TrafficConnectionsQuery {
        var query = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: MonitorFeed.mostConnections)
        if preferences.userScope == .all { query.includeOtherUsers = true }
        query.seenSince = since.map { Int64($0.timeIntervalSince1970) }
        return query
    }
    /// The list is cut to the newest connections, and what it is narrowed to may be older than all of them: of hundreds blocked in a day the page
    /// showed a handful. The service is asked for those by themselves. `isAll`: together with `newest` they are all there are.
    static func behindTheCut(
        _ newest: [TrafficConnectionRow], like query: TrafficConnectionsQuery, narrowing: (filter: MonitorFilter, search: String),
        from traffic: any TrafficSource
    ) async throws -> (rows: [TrafficConnectionRow], isAll: Bool) {
        guard newest.count >= query.limit else { return ([], true) }
        var wanted = query
        switch narrowing.filter {
        case .all: break
        case .allowed: wanted.outcome = .allowed
        case .denied: wanted.outcome = .denied
        case .incoming: wanted.direction = .incoming
        case .outgoing: wanted.direction = .outgoing
        }
        var found = narrowing.filter == .all ? [] : try await traffic.connections(wanted)
        let isAll = narrowing.filter != .all && found.count < query.limit
        let text = narrowing.search.trimmingCharacters(in: .whitespacesAndNewlines)
        // The service does not know the names this app gives to parts of macOS, so what a search finds is never sure to be all.
        if !text.isEmpty, !isAll {
            wanted.text = text
            found += try await traffic.connections(wanted)
        }
        var seen = Set(newest.map(\.connectionID))
        return (found.filter { seen.insert($0.connectionID).inserted }, isAll)
    }
    /// The newest blocked connection of each app and place since `cutoff`, newest first, no more than any page shows.
    static func newestOfEachPlace(_ connections: [MonitorConnection], since cutoff: Date) -> [MonitorConnection] {
        var seen = Set<String>()
        return Array(
            connections.filter { $0.outcome == .denied && $0.lastSeen >= cutoff }.sorted { $0.lastSeen > $1.lastSeen }
                .filter { seen.insert($0.processPath + "\u{1f}" + $0.displayHost).inserted }.prefix(mostDenials))
    }
}
