import Clocks
import Foundation
import Darwin
import Observation
import ConnectionHistory
import PolicyWire
import AgentClient

public enum MonitorFilter: String, CaseIterable, Identifiable, Sendable {
    case all, allowed, denied, incoming, outgoing
    public var id: String { rawValue }
    var title: String { tr(rawValue.capitalized) }
}
public enum MonitorLevel: String, Sendable { case process, domain, host, address }
public enum MonitorOutcome: String, Sendable { case allowed, denied, unknown }

/// One connection as the monitor shows it, whichever source supplied it.
public struct MonitorConnection: Identifiable, Equatable, Sendable {
    public var id: String
    public var processPath: String
    public var host: String?
    public var domain: String?
    public var remoteAddress: String
    public var remotePort: UInt16?
    public var outcome: MonitorOutcome
    public var ruleID: String?
    public var direction: Direction?
    public var transport: String?
    public var firstSeen: Date
    public var lastSeen: Date
    public var sent: UInt64
    public var received: UInt64
    public var closed: Bool
    public var assertedHostname: String?
    /// Where the server is, when the service looked it up.
    public var location: TrafficLocation?
    /// Whose connection this is. Only present when the service sends other users' rows (administrator view).
    public var userID: UInt32?
    /// The helper that opened the connection for the app (`ssh` for an editor), when it is not the app itself.
    public var via: String?
    /// String work only: `URL(fileURLWithPath:)` asks the file system whether the path is a directory, and this runs for every
    /// connection on every poll (it kept the main thread busy with a day of history).
    public var processName: String { (processPath as NSString).lastPathComponent }
    public var displayHost: String { host ?? remoteAddress }
    public var viaName: String? { via.map { ($0 as NSString).lastPathComponent } }
    /// A connection to an iCloud Private Relay ingress server: where it really goes is hidden from this Mac.
    public var throughPrivateRelay: Bool { (host ?? domain).map(PrivateRelay.isIngress) ?? false }

    public enum Direction: String, Sendable { case incoming, outgoing }

    public init(history record: ConnectionRecord) {
        let d = record.descriptor
        id = d.flowID
        processPath = d.executablePath
        host = d.verifiedHostnames.first
        domain = d.verifiedHostnames.first.flatMap { AlertRuleBuilder.registrableDomain($0) }
        remoteAddress = d.remoteAddress
        remotePort = d.remotePort
        outcome = MonitorOutcome(rawValue: d.historicalVerdict.rawValue) ?? .unknown
        ruleID = d.historicalRuleID
        direction = d.direction == .incoming ? .incoming : .outgoing
        transport = d.transport.rawValue
        firstSeen = d.startedAt
        lastSeen = record.latest?.observedAt ?? d.startedAt
        sent = record.latest?.cumulative.sent ?? 0
        received = record.latest?.cumulative.received ?? 0
        closed = record.latest?.closed ?? false
        assertedHostname = d.assertedHostname
    }
    public init(traffic row: TrafficConnectionRow) {
        id = row.connectionID
        processPath = row.process
        host = row.host
        domain = row.domain
        remoteAddress = row.remoteAddress ?? row.host ?? "unknown"
        remotePort = row.remotePort == 0 ? nil : row.remotePort
        outcome = MonitorOutcome(rawValue: row.outcome.rawValue) ?? .unknown
        ruleID = row.ruleID
        direction = nil
        transport = nil
        firstSeen = Date(timeIntervalSince1970: TimeInterval(row.firstSeen))
        lastSeen = Date(timeIntervalSince1970: TimeInterval(row.lastSeen))
        sent = row.bytesOut
        received = row.bytesIn
        closed = row.closedAt != nil
        assertedHostname = nil
        userID = row.userID
        location = row.location
        via = row.via.flatMap { $0 == row.process ? nil : $0 }
    }
    public init(
        id: String, processPath: String, host: String? = nil, remoteAddress: String, remotePort: UInt16? = 443, outcome: MonitorOutcome = .allowed,
        ruleID: String? = nil, direction: Direction? = .outgoing, firstSeen: Date, lastSeen: Date? = nil, sent: UInt64 = 0, received: UInt64 = 0,
        via: String? = nil
    ) {
        self.id = id
        self.processPath = processPath
        self.host = host
        domain = host.flatMap { AlertRuleBuilder.registrableDomain($0) }
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.outcome = outcome
        self.ruleID = ruleID
        self.direction = direction
        transport = "tcp"
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
        self.sent = sent
        self.received = received
        closed = false
        assertedHostname = nil
        self.via = via
    }
}

/// iCloud Private Relay's ingress servers. Connections to them carry other traffic, so the map shows them as one docked pill.
public enum PrivateRelay {
    static let ingressSuffixes = [
        "mask.icloud.com", "mask-h2.icloud.com", "mask-api.icloud.com", "mask-canary.icloud.com", "mask.apple-dns.net", "mask-api.fe.apple-dns.net"
    ]
    public static func isIngress(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ingressSuffixes.contains { h == $0 || h.hasSuffix("." + $0) }
    }
}

/// The time window a row's activity strip covers: `count` buckets of `step` seconds from `start`.
public struct ActivityWindow: Equatable, Sendable {
    public var start: Date, step: TimeInterval, count: Int
    public init(start: Date, end: Date, count: Int = 12) {
        self.start = start
        self.count = count
        step = max(1, end.timeIntervalSince(start) / Double(count))
    }
}

public struct MonitorRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let level: MonitorLevel
    public let title: String
    public var subtitle: String?
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public var connections = 0
    public var allowed = 0
    public var denied = 0
    public var lastActivity: Date?
    public var flowIDs: [String] = []
    public var children: [MonitorRow]?
    /// Set on an "App via helper" row and the rows under it: rules made from them name the helper too.
    public var via: String?
    /// Bytes sent and received per bucket of the activity window, each connection spread evenly over the time it was open.
    public var activitySent: [UInt64] = []
    public var activityReceived: [UInt64] = []
    public var total: UInt64 { sent + received }
}

public struct ChartPoint: Identifiable, Equatable, Sendable {
    public let date: Date
    public let sent: UInt64
    public let received: UInt64
    public let denied: Int
    public var id: Date { date }
    public init(date: Date, sent: UInt64, received: UInt64, denied: Int = 0) {
        self.date = date
        self.sent = sent
        self.received = received
        self.denied = denied
    }
}

/// Whether an address is local for the monitor: what a "Local Network" rule matches (the engine's built-in set, through the
/// service's `LocalAddress`, which the map labels use too), loopback and the broadcast address, and the user's own ranges.
enum LocalAddress {
    private static let thisMachine = ["127.0.0.0/8", "::1/128", "255.255.255.255/32"]
    static func isLocal(_ address: String, additionalRanges: [String] = []) -> Bool {
        if PolicyWire.LocalAddress.isLocal(address) { return true }
        guard let bytes = parse(address) else { return false }
        return (thisMachine + additionalRanges).contains { contains($0, bytes) }
    }
    private static func contains(_ range: String, _ address: [UInt8]) -> Bool {
        let parts = range.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard let base = parts.first.flatMap({ parse(String($0)) }), base.count == address.count else { return false }
        let bits = parts.count == 2 ? Int(parts[1]) : base.count * 8
        guard let bits, (0...base.count * 8).contains(bits) else { return false }
        for index in 0..<base.count {
            let remaining = bits - index * 8
            if remaining <= 0 { break }
            let mask: UInt8 = remaining >= 8 ? 0xFF : ~(0xFF >> UInt8(remaining))
            if base[index] & mask != address[index] & mask { return false }
        }
        return true
    }
    /// The address bytes: 4 for IPv4 (also an IPv4-mapped IPv6 address), 16 for IPv6. nil for anything else.
    private static func parse(_ text: String) -> [UInt8]? {
        let t = text.trimmingCharacters(in: .whitespaces)
        var v4 = in_addr()
        if inet_pton(AF_INET, t, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, t, &v6) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        return bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF ? Array(bytes[12...]) : bytes
    }
}

/// Pure aggregation over connections. No state, nothing is re-evaluated against current rules.
public enum MonitorAggregator {
    static func domain(of c: MonitorConnection) -> (key: String, level: MonitorLevel) {
        if let d = c.domain ?? c.host.flatMap({ AlertRuleBuilder.registrableDomain($0) }) { return (d, .domain) }
        if let h = c.host { return (h, .domain) }
        return (c.remoteAddress, .address)
    }

    public static func visible(
        _ all: [MonitorConnection], filter: MonitorFilter, search: String, range: MonitorRange, includeLocal: Bool = true,
        additionalLocalRanges: [String] = [], now: Date
    ) -> [MonitorConnection] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.filter { c in
            if let seconds = range.seconds, now.timeIntervalSince(c.lastSeen) > seconds { return false }
            switch filter {
            case .all: break
            case .allowed: if c.outcome != .allowed { return false }
            case .denied: if c.outcome != .denied { return false }
            // A row with no direction (every row of the service) is neither: these filters must not pass what they cannot tell.
            case .incoming: if c.direction != .incoming { return false }
            case .outgoing: if c.direction != .outgoing { return false }
            }
            if !includeLocal, c.location?.kind == .localNetwork || LocalAddress.isLocal(c.remoteAddress, additionalRanges: additionalLocalRanges) {
                return false
            }
            if q.isEmpty { return true }
            return [c.processPath, c.via ?? "", c.remoteAddress, c.assertedHostname ?? "", c.host ?? "", c.domain ?? ""].contains {
                $0.lowercased().contains(q)
            }
        }
    }

    private static func accumulate(_ row: inout MonitorRow, _ c: MonitorConnection, window: ActivityWindow? = nil) {
        if let window { spread(c, over: window, into: &row) }
        row.sent += c.sent
        row.received += c.received
        row.connections += 1
        switch c.outcome {
        case .allowed: row.allowed += 1
        case .denied: row.denied += 1
        case .unknown: break
        }
        if row.lastActivity.map({ c.lastSeen > $0 }) ?? true { row.lastActivity = c.lastSeen }
        row.flowIDs.append(c.id)
    }

    static func spread(_ c: MonitorConnection, over w: ActivityWindow, into row: inout MonitorRow) {
        if row.activitySent.count != w.count {
            row.activitySent = Array(repeating: 0, count: w.count)
            row.activityReceived = Array(repeating: 0, count: w.count)
        }
        let from = max(0, c.firstSeen.timeIntervalSince(w.start) / w.step)
        let to = min(Double(w.count), c.lastSeen.timeIntervalSince(w.start) / w.step)
        guard to >= 0, from < Double(w.count) else { return }
        let first = min(w.count - 1, Int(from))
        let last = min(w.count - 1, max(first, Int(to)))
        let span = max(to - from, 1e-9)
        for b in first...last {
            let share = first == last ? 1 : max(0, min(Double(b + 1), to) - max(Double(b), from)) / span
            row.activitySent[b] += UInt64((Double(c.sent) * share).rounded())
            row.activityReceived[b] += UInt64((Double(c.received) * share).rounded())
        }
    }

    public static func sorted(_ rows: [MonitorRow], by sort: MonitorSort) -> [MonitorRow] {
        func less(_ a: MonitorRow, _ b: MonitorRow) -> Bool {
            switch sort {
            case .traffic: return a.total != b.total ? a.total > b.total : a.title < b.title
            case .name: return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            case .lastActivity:
                return (a.lastActivity ?? .distantPast) != (b.lastActivity ?? .distantPast)
                    ? (a.lastActivity ?? .distantPast) > (b.lastActivity ?? .distantPast) : a.title < b.title
            case .connections: return a.connections != b.connections ? a.connections > b.connections : a.title < b.title
            case .denied: return a.denied != b.denied ? a.denied > b.denied : a.title < b.title
            }
        }
        return rows.sorted(by: less).map {
            var r = $0
            r.children = r.children.map { $0.sorted(by: less) }
            return r
        }
    }
    /// One level of the tree: the row a connection belongs to there, or nil to skip the level for it (no helper).
    private struct Level: Sendable {
        let key: @Sendable (MonitorConnection) -> (title: String, level: MonitorLevel, subtitle: String?)?
        /// Rows of this level mark their subtree with the connection's helper.
        var marksVia = false
    }
    private static let processLevel = Level { ($0.processName, .process, $0.processPath) }
    /// "VSCodium via ssh", as in the reference.
    /// Subtitle is the app's path (its icon and signature); the helper is in `via`.
    private static let viaLevel = Level(
        key: { c in c.viaName.map { (String(format: tr("%@ via %@"), c.processName, $0), .process, c.processPath) } }, marksVia: true)
    /// The app and its helper as one row, for the domain and host groupings.
    private static let processWithViaLevel = Level(
        key: { c in (c.viaName.map { String(format: tr("%@ via %@"), c.processName, $0) } ?? c.processName, .process, c.processPath) }, marksVia: true)
    private static let domainLevel = Level { c in
        let d = domain(of: c)
        return (d.key, d.level, nil)
    }
    private static let hostLevel = Level { c in c.host.map { ($0, .host, nil) } ?? (c.remoteAddress, .address, nil) }

    /// Program › helper › domain › host, as in the reference (Domain and Host groupings put the program under the server).
    /// A level with a single child of the same name is folded away, so a domain contacted under its own name has no host rows.
    public static func rows(_ connections: [MonitorConnection], hierarchy: MonitorHierarchy, window: ActivityWindow? = nil) -> [MonitorRow] {
        switch hierarchy {
        case .process: return tree(connections, [processLevel, viaLevel, domainLevel, hostLevel], parent: nil, via: nil, window: window)
        case .domain: return tree(connections, [domainLevel, processWithViaLevel], parent: nil, via: nil, window: window)
        case .host:
            let host = Level { ($0.displayHost, IPAddressText.isIP($0.displayHost) ? .address : .host, nil) }
            return tree(connections, [host, processWithViaLevel], parent: nil, via: nil, window: window)
        }
    }
    private static func tree(_ connections: [MonitorConnection], _ levels: ArraySlice<Level>, parent: String?, via: String?, window: ActivityWindow?)
        -> [MonitorRow]
    {
        guard let level = levels.first else { return [] }
        var order: [String] = []
        var groups: [String: (row: MonitorRow, members: [MonitorConnection])] = [:]
        var skipped: [MonitorConnection] = []
        for c in connections {
            guard let k = level.key(c) else {
                skipped.append(c)
                continue
            }
            let local = "\(k.level.rawValue):\(k.title)"
            if groups[local] == nil {
                order.append(local)
                var row = MonitorRow(id: parent.map { $0 + ">" + local } ?? local, level: k.level, title: k.title, subtitle: k.subtitle)
                row.via = level.marksVia ? c.via : via
                groups[local] = (row, [])
            }
            accumulate(&groups[local]!.row, c, window: window)
            groups[local]!.members.append(c)
        }
        var rows = order.map { local -> MonitorRow in
            let group = groups[local]!
            var row = group.row
            let children = tree(group.members, levels.dropFirst(), parent: row.id, via: row.via, window: window)
            row.children = children.isEmpty || (children.count == 1 && children[0].title == row.title && children[0].children == nil) ? nil : children
            return row
        }
        if !skipped.isEmpty { rows += tree(skipped, levels.dropFirst(), parent: parent, via: via, window: window) }
        return rows.sorted { $0.total != $1.total ? $0.total > $1.total : $0.title < $1.title }
    }

    public static func chart(_ snapshot: UserHistorySnapshot, range: MonitorRange, now: Date) -> [ChartPoint] {
        let tier: String = {
            switch range {
            case .fiveMinutes: "recent"
            case .hour: "hour"
            case .day, .all: "day"
            }
        }()
        var buckets = snapshot.timeline.filter { $0.tierID == tier }
        if buckets.isEmpty, let any = snapshot.timeline.first?.tierID { buckets = snapshot.timeline.filter { $0.tierID == any } }
        if let seconds = range.seconds { buckets = buckets.filter { now.timeIntervalSince($0.start) <= seconds } }
        return buckets.sorted { $0.start < $1.start }.map { ChartPoint(date: $0.start, sent: $0.traffic.sent, received: $0.traffic.received) }
    }
    public static func chart(_ points: [TrafficSeriesPoint]) -> [ChartPoint] {
        points.sorted { $0.start < $1.start }.map {
            ChartPoint(
                date: Date(timeIntervalSince1970: TimeInterval($0.start)), sent: $0.totals.bytesOut, received: $0.totals.bytesIn, denied: Int($0.totals.denied))
        }
    }
    /// Series window for a range: step sized to give about 30 to 170 points.
    public static func seriesQuery(range: MonitorRange, now: Date) -> TrafficSeriesQuery {
        let to = Int64(now.timeIntervalSince1970)
        let (span, step): (Int64, Int64) = {
            switch range {
            case .fiveMinutes: (300, 10)
            case .hour: (3600, 60)
            case .day: (86_400, 600)
            case .all: (7 * 86_400, 3600)
            }
        }()
        return TrafficSeriesQuery(dimension: .all, from: to - span, to: to, step: step)
    }
}

@MainActor @Observable public final class MonitorModel {
    /// Local history store (demonstration and tests).
    public var source: (any HistorySource)?
    /// The policy service's statistics. When set it is used instead of `source`.
    public var trafficSource: (any TrafficSource)?
    public private(set) var connections: [MonitorConnection] = []
    public private(set) var chart: [ChartPoint] = []
    public private(set) var hiddenConnections: UInt64 = 0
    public private(set) var hiddenTraffic = TrafficCounter()
    public private(set) var hasData = false
    /// Set when the service reports that its statistics are paused (rollback detected) or unavailable.
    public private(set) var statisticsProblem: String?
    public private(set) var status = "Not connected to the policy service."
    public private(set) var busy = false
    /// Display preferences live in `AppSettings.Monitor` so the Monitor pane in Settings and this window stay one state.
    public var readPreferences: () -> AppSettings.Monitor = { AppSettings.Monitor() }
    public var writePreferences: (AppSettings.Monitor) -> Void = { _ in }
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
    public var filter: MonitorFilter = .all
    /// The filters that can work for the connections shown: Incoming and Outgoing need a direction, which only the local history
    /// has. A view lists these instead of `MonitorFilter.allCases`.
    public var availableFilters: [MonitorFilter] {
        let hasDirection = connections.contains { $0.direction != nil }
        return MonitorFilter.allCases.filter { hasDirection || ($0 != .incoming && $0 != .outgoing) }
    }
    /// Only connections through iCloud Private Relay (the map's Private Relay pill).
    public var onlyPrivateRelay = false
    /// The world map and the places selected on it.
    public let geo: GeoMapModel
    /// Where this Mac is, for the map: a place set by hand, else the time zone.
    public let here = MyLocationProvider()
    public var search = ""
    public var pendingHide: MonitorRow?
    public var clock: any WallClock
    /// Receives rule IDs that decided connections (local history only; the service counts usage itself).
    public var onRuleUse: (([String: Date]) -> Void)?
    /// Called with every fetched connection, for rule actions such as notifications and sounds.
    public var onConnections: (([MonitorConnection]) -> Void)?

    public init(clock: any WallClock = SystemClock()) {
        self.clock = clock
        geo = GeoMapModel(clock: clock)
        here.manual = { [unowned self] in self.myLocation }
    }

    public var records: [MonitorConnection] {
        let all = MonitorAggregator.visible(
            connections, filter: filter, search: search, range: range, includeLocal: includeLocalNetwork,
            additionalLocalRanges: readPreferences().additionalLocalRanges, now: clock.now())
        let places = geo.selectedLocations
        let placed = places.isEmpty ? all : all.filter { $0.location.map(places.contains) ?? false }
        return onlyPrivateRelay ? placed.filter(\.throughPrivateRelay) : placed
    }
    /// Connections through iCloud Private Relay in the current range and filters (the count on its pill).
    public var privateRelayCount: Int {
        MonitorAggregator.visible(
            connections, filter: filter, search: search, range: range, includeLocal: includeLocalNetwork,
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
    /// The last five minutes for the Control Center chart: sent above the axis, received below, denied marked.
    public private(set) var recent: [ChartPoint] = []
    /// Totals for the last 24 hours, for the Control Center widgets.
    public private(set) var daily = DailySummary()
    /// Rule IDs that belong to blocklists, so blocked connections can be counted apart from other denials.
    public var blocklistRuleIDs: () -> Set<String> = { [] }
    /// The five most active applications in the last five minutes by traffic.
    public func topApps(now: Date, limit: Int = 5) -> [MonitorRow] {
        let recentConnections = connections.filter { now.timeIntervalSince($0.lastSeen) <= 300 }
        return Array(MonitorAggregator.sorted(MonitorAggregator.rows(recentConnections, hierarchy: .process), by: .traffic).prefix(limit))
    }
    public var totals: (sent: UInt64, received: UInt64, connections: Int, denied: Int) {
        let rs = records
        return (rs.reduce(0) { $0 + $1.sent }, rs.reduce(0) { $0 + $1.received }, rs.count, rs.filter { $0.outcome == .denied }.count)
    }
    /// Denied connections of the last 24 hours decided by a blocklist rule.
    func blockedCount(now: Date) -> Int {
        let ids = blocklistRuleIDs()
        return connections.filter { $0.outcome == .denied && ($0.ruleID.map(ids.contains) ?? false) && now.timeIntervalSince($0.lastSeen) <= 86_400 }.count
    }
    /// The 24-hour blocked count of the service: its own list of the day's denials, so the Monitor range and its row limit do
    /// not shrink it. Falls back to the fetched list when that request fails.
    private func blockedCount(from traffic: any TrafficSource, now: Date) async -> Int {
        let ids = blocklistRuleIDs()
        if ids.isEmpty { return 0 }
        var query = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: Self.blockedPageSize)
        query.outcome = .denied
        query.seenSince = Int64(now.timeIntervalSince1970 - 86_400)
        if userScope == .all { query.includeOtherUsers = true }
        var seen = Set<String>()
        var count = 0
        for page in 0..<Self.blockedMaxPages {
            query.offset = page * Self.blockedPageSize
            guard let rows = try? await traffic.connections(query) else { return blockedCount(now: now) }
            let fresh = rows.filter { seen.insert($0.connectionID).inserted }
            let since = query.seenSince ?? .min
            count += fresh.filter { $0.outcome == .denied && $0.lastSeen >= since && ($0.ruleID.map(ids.contains) ?? false) }.count
            if rows.count < Self.blockedPageSize || fresh.isEmpty { break }
        }
        return count
    }
    private static let blockedPageSize = 1000
    private static let blockedMaxPages = 10
    public func records(for row: MonitorRow) -> [MonitorConnection] {
        let ids = Set(row.flowIDs)
        return records.filter { ids.contains($0.id) }
    }
    /// Denied connections seen in the last five minutes, for the Control Center panel.
    public func recentlyDenied(now: Date) -> [MonitorConnection] {
        connections.filter { $0.outcome == .denied && now.timeIntervalSince($0.lastSeen) <= 300 }.sorted { $0.lastSeen > $1.lastSeen }
    }
    public var hasSource: Bool { trafficSource != nil || source != nil }

    /// `background` is the regular poll: it runs light while no view watches (see `watchers`). Explicit refreshes are full.
    public func refresh(background: Bool = false) async {
        guard !busy else { return }
        if let trafficSource { await refresh(traffic: trafficSource, light: background && watchers == 0) } else if let source { await refresh(history: source) }
        if geo.visible, !(background && watchers == 0) { await geo.refresh(range: range, userScope: userScope) }
    }
    /// Demonstration only: gives history connections a location, since the local history store has none.
    public var locate: ((String) -> TrafficLocation?)?
    /// Views that show live connection details (the monitor, the destinations list, the menu bar panel). While none is open
    /// the app runs light: each poll fetches only the five-minute series the menu bar item draws, and the full connection list
    /// (needed for the destinations log and the denied counts) once every `idleFullRefresh` seconds.
    public private(set) var watchers = 0
    public func watch() {
        watchers += 1
        lastFull = .distantPast
    }
    public func unwatch() { watchers = max(0, watchers - 1) }
    public var idleFullRefresh: TimeInterval = 30
    private var lastFull = Date.distantPast

    private func refresh(traffic: any TrafficSource, light: Bool) async {
        busy = true
        defer { busy = false }
        let now = clock.now()
        if light, now.timeIntervalSince(lastFull) < idleFullRefresh, hasData {
            if let rs = try? await traffic.series(MonitorAggregator.seriesQuery(range: .fiveMinutes, now: now)) { recent = MonitorAggregator.chart(rs) }
            return
        }
        lastFull = now
        do {
            var query = TrafficConnectionsQuery(sort: .lastSeenDescending, limit: 1000)
            if userScope == .all { query.includeOtherUsers = true }
            if let seconds = range.seconds { query.seenSince = Int64(now.timeIntervalSince1970 - seconds) }
            async let rows = traffic.connections(query)
            async let overview = traffic.overview()
            async let series = traffic.series(MonitorAggregator.seriesQuery(range: range, now: now))
            async let recentSeries = traffic.series(MonitorAggregator.seriesQuery(range: .fiveMinutes, now: now))
            async let daySeries = traffic.series(MonitorAggregator.seriesQuery(range: .day, now: now))
            let (r, o, s, rs, ds) = try await (rows, overview, series, recentSeries, daySeries)
            recent = MonitorAggregator.chart(rs)
            var day = DailySummary()
            for p in ds {
                day.sent += p.totals.bytesOut
                day.received += p.totals.bytesIn
                day.denied += Int(p.totals.denied)
            }
            daily = day
            connections = r.map(MonitorConnection.init(traffic:))
            onConnections?(connections)
            daily.blocked = await blockedCount(from: traffic, now: now)
            chart = MonitorAggregator.chart(s)
            hiddenTraffic = TrafficCounter(sent: o.hidden.bytesOut, received: o.hidden.bytesIn)
            hiddenConnections = o.hidden.connections
            hasData = true
            statisticsProblem = nil
            status =
                userScope == .all
                ? "Statistics from the policy service for all users. Outcomes are as recorded, not re-evaluated against current rules."
                : "Statistics from the policy service for your user. Outcomes are as recorded, not re-evaluated against current rules."
        } catch {
            status = "Statistics request failed: \(Self.describe(error))"
            if case AgentClientError.service(let reply) = error, reply.failure?.isStatistics == true { statisticsProblem = Self.describe(error) }
        }
    }
    private func refresh(history source: any HistorySource) async {
        busy = true
        defer { busy = false }
        do {
            let s = try await source.fetchHistory()
            apply(s)
            status = "History for UID \(s.userID). Outcomes are as recorded and are not re-evaluated against current rules."
            var used: [String: Date] = [:]
            for c in connections { if let id = c.ruleID { used[id] = max(used[id] ?? .distantPast, c.lastSeen) } }
            if !used.isEmpty { onRuleUse?(used) }
        } catch { status = "History request failed: \(error)" }
    }
    private func apply(_ s: UserHistorySnapshot) {
        connections = s.connections.map(MonitorConnection.init(history:)).map {
            var c = $0
            c.location = locate?(c.remoteAddress)
            return c
        }
        onConnections?(connections)
        chart = MonitorAggregator.chart(s, range: range, now: clock.now())
        recent = MonitorAggregator.chart(s, range: .fiveMinutes, now: clock.now())
        var day = DailySummary()
        for p in MonitorAggregator.chart(s, range: .day, now: clock.now()) {
            day.sent += p.sent
            day.received += p.received
            day.denied += p.denied
        }
        day.denied = max(day.denied, connections.filter { $0.outcome == .denied && clock.now().timeIntervalSince($0.lastSeen) <= 86_400 }.count)
        daily = day
        daily.blocked = blockedCount(now: clock.now())
        hiddenConnections = s.hiddenConnections
        hiddenTraffic = s.hiddenTraffic
        hasData = true
    }
    static func describe(_ error: any Error) -> String {
        if case AgentClientError.service(let reply) = error { return ServiceText.describe(reply) }
        return String(describing: error)
    }

    /// Hide is destructive in current history. The caller confirms first via `pendingHide`.
    public func hide(_ row: MonitorRow) async {
        busy = true
        defer { busy = false }
        do {
            if let trafficSource {
                let r = try await trafficSource.hide(flowIDs: row.flowIDs)
                busy = false
                await refresh(traffic: trafficSource, light: false)
                busy = true
                status = "Identifying details for \(r.hiddenInTraffic) connection(s) were removed from the service's statistics."
            } else if let source {
                for id in row.flowIDs { try await source.hide(flowID: id) }
                apply(try await source.fetchHistory())
                status = "Identifying details for \(row.flowIDs.count) connection(s) were removed from current history and aggregated."
            } else {
                status = "Not connected."
            }
        } catch {
            status = "Hide was not confirmed: \(Self.describe(error)). Refresh before retrying."
            if let source, trafficSource == nil, let s = try? await source.fetchHistory() { apply(s) }
        }
        pendingHide = nil
    }
}

public enum ByteFormat {
    public static func string(_ bytes: UInt64, bits: Bool = false) -> String {
        let value = bits ? Double(bytes) * 8 : Double(bytes)
        let units = bits ? ["b", "kb", "Mb", "Gb", "Tb"] : ["B", "KB", "MB", "GB", "TB"]
        var v = value
        var i = 0
        while v >= 1000, i < units.count - 1 {
            v /= 1000
            i += 1
        }
        return i == 0 ? "\(Int(v)) \(units[0])" : String(format: "%.1f %@", v, units[i])
    }
}
