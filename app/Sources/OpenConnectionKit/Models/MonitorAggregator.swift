import Foundation
import PolicyCore
import PolicyWire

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
        // What counts as local is the engine's: the local-network set a rule matches, this machine, broadcast and the user's own ranges.
        let local = LocalNetwork(additionalRanges: additionalLocalRanges)
        return all.filter { c in
            if let seconds = range.seconds, now.timeIntervalSince(c.lastSeen) > seconds { return false }
            switch filter {
            case .all: break
            case .allowed: if c.outcome != .allowed { return false }
            case .denied: if c.outcome != .denied { return false }
            // A row with no direction (one an old version recorded) is neither: these filters must not pass what they cannot tell.
            case .incoming: if c.direction != .incoming { return false }
            case .outgoing: if c.direction != .outgoing { return false }
            }
            if !includeLocal, c.location?.kind == .localNetwork || local.isLocalTraffic(c.remoteAddress) {
                return false
            }
            if q.isEmpty { return true }
            // The list calls a part of macOS by what it does, so that name is searched as well.
            let names = [c.processName, c.viaName ?? ""]
            return (names + [c.processPath, c.via ?? "", c.remoteAddress, c.assertedHostname ?? "", c.host ?? "", c.domain ?? ""]).contains {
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
        let opened = c.firstSeen.timeIntervalSince(w.start) / w.step
        let closed = c.lastSeen.timeIntervalSince(w.start) / w.step
        let from = max(0, opened)
        let to = min(Double(w.count), closed)
        guard to >= 0, from < Double(w.count) else { return }
        let first = min(w.count - 1, Int(from))
        let last = min(w.count - 1, max(first, Int(to)))
        // What went before or after the window is not shown in it: each bar takes its part of the whole time the connection was open.
        let span = closed - opened
        for b in first...last {
            let share = span <= 0 ? 1 : max(0, min(Double(b + 1), to) - max(Double(b), from)) / span
            row.activitySent[b] += UInt64((Double(c.sent) * share).rounded())
            row.activityReceived[b] += UInt64((Double(c.received) * share).rounded())
        }
    }

    public static func sorted(_ rows: [MonitorRow], by sort: MonitorSort) -> [MonitorRow] {
        // Two programs of one name read alike. Their ids settle it, or they would swap places each time one passed the other in traffic.
        func earlier(_ a: MonitorRow, _ b: MonitorRow) -> Bool { a.title != b.title ? a.title < b.title : a.id < b.id }
        func less(_ a: MonitorRow, _ b: MonitorRow) -> Bool {
            switch sort {
            case .traffic: return a.total != b.total ? a.total > b.total : earlier(a, b)
            case .name:
                let names = a.title.localizedCaseInsensitiveCompare(b.title)
                return names == .orderedSame ? a.id < b.id : names == .orderedAscending
            case .lastActivity:
                return (a.lastActivity ?? .distantPast) != (b.lastActivity ?? .distantPast)
                    ? (a.lastActivity ?? .distantPast) > (b.lastActivity ?? .distantPast) : earlier(a, b)
            case .connections: return a.connections != b.connections ? a.connections > b.connections : earlier(a, b)
            case .denied: return a.denied != b.denied ? a.denied > b.denied : earlier(a, b)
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
        /// What tells the rows of this level apart. Programs are told apart by their paths: two of one name get two rows, since a rule
        /// made from a row names one program.
        var identity: @Sendable (MonitorConnection, _ title: String) -> String = { _, title in title }
    }
    private static let processLevel = Level(key: { ($0.processName, .process, $0.processPath) }, identity: { c, _ in c.processPath })
    /// "VSCodium via ssh", as in the reference.
    /// Subtitle is the app's path (its icon and signature); the helper is in `via`.
    private static let viaLevel = Level(
        key: { c in c.viaName.map { (String(format: tr("%@ via %@"), c.processName, $0), .process, c.processPath) } }, marksVia: true,
        identity: { c, _ in appAndHelper(c) })
    /// The app and its helper as one row, for the domain and host groupings.
    private static let processWithViaLevel = Level(
        key: { c in (c.viaName.map { String(format: tr("%@ via %@"), c.processName, $0) } ?? c.processName, .process, c.processPath) }, marksVia: true,
        identity: { c, _ in appAndHelper(c) })
    private static func appAndHelper(_ c: MonitorConnection) -> String { c.via.map { c.processPath + "\u{1f}" + $0 } ?? c.processPath }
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
            let host = Level { ($0.displayHost, IPAddressSyntax.isValid($0.displayHost) ? .address : .host, nil) }
            return tree(connections, [host, processWithViaLevel], parent: nil, via: nil, window: window)
        }
    }
    private static func reported(by members: [MonitorConnection], for address: String) -> String? {
        let claims = Set(members.map { $0.remoteAddress == address && ($0.host ?? address) == address ? $0.assertedHostname : nil })
        return claims.count == 1 ? claims.first ?? nil : nil
    }
    private static func tree(
        _ connections: [MonitorConnection], _ levels: ArraySlice<Level>, parent: String?, via: String?, program: String? = nil,
        server: MonitorRow.Server? = nil, window: ActivityWindow?
    ) -> [MonitorRow] {
        guard let level = levels.first else { return [] }
        var order: [String] = []
        var groups: [String: (row: MonitorRow, members: [MonitorConnection])] = [:]
        var skipped: [MonitorConnection] = []
        for c in connections {
            guard let k = level.key(c) else {
                skipped.append(c)
                continue
            }
            let local = "\(k.level.rawValue):\(level.identity(c, k.title))"
            if groups[local] == nil {
                order.append(local)
                var row = MonitorRow(id: parent.map { $0 + ">" + local } ?? local, level: k.level, title: k.title, subtitle: k.subtitle)
                row.via = level.marksVia ? c.via : via
                if k.level == .process { row.server = server }
                row.program = k.level == .process ? k.subtitle : program
                groups[local] = (row, [])
            }
            accumulate(&groups[local]!.row, c, window: window)
            groups[local]!.members.append(c)
        }
        var rows = order.map { local -> MonitorRow in
            let group = groups[local]!
            var row = group.row
            if row.level != .process { row.reported = reported(by: group.members, for: row.title) }
            let below = row.level == .process ? server : MonitorRow.Server(level: row.level, title: row.title)
            let children = tree(
                group.members, levels.dropFirst(), parent: row.id, via: row.via, program: row.program, server: below, window: window)
            row.children = children.isEmpty || (children.count == 1 && children[0].title == row.title && children[0].children == nil) ? nil : children
            return row
        }
        if !skipped.isEmpty {
            rows += tree(skipped, levels.dropFirst(), parent: parent, via: via, program: program, server: server, window: window)
        }
        return rows.sorted { $0.total != $1.total ? $0.total > $1.total : $0.title < $1.title }
    }

    public static func chart(_ snapshot: UserHistorySnapshot, range: MonitorRange, now: Date) -> [ChartPoint] {
        let tier: String = {
            switch range {
            case .fiveMinutes: "recent"
            case .hour: "hour"
            case .day, .week, .month, .year, .all: "day"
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
    /// The same bars from single connections, for a filter: the service adds up only whole ranges. Each connection is spread evenly over the
    /// time it was open.
    static func chart(of connections: [MonitorConnection], like points: [ChartPoint]) -> [ChartPoint] {
        guard let first = points.first?.date, let last = points.last?.date else { return [] }
        let step = ChartWindow.step(points)
        let count = min(Self.mostBars, Int((last.timeIntervalSince(first) / step).rounded()) + 1)
        let window = ActivityWindow(start: first, end: first.addingTimeInterval(step * Double(count)), count: count)
        var sums = MonitorRow(id: "", level: .process, title: "")
        var denied = Array(repeating: 0, count: count)
        for c in connections {
            spread(c, over: window, into: &sums)
            let bar = Int((c.lastSeen.timeIntervalSince(first) / step).rounded(.down))
            if c.outcome == .denied, denied.indices.contains(bar) { denied[bar] += 1 }
        }
        return denied.indices.map { i in
            ChartPoint(
                date: first.addingTimeInterval(step * Double(i)), sent: sums.activitySent.isEmpty ? 0 : sums.activitySent[i],
                received: sums.activityReceived.isEmpty ? 0 : sums.activityReceived[i], denied: denied[i])
        }
    }
    private static let mostBars = 2_000
    /// What the chart shows of all time.
    static let longestSeries: TimeInterval = 3650 * 86_400
    /// Series window for a range: step sized to give about 30 to 170 points, up to all time as the last ten years in 30-day steps (the
    /// service's last tier).
    public static func seriesQuery(range: MonitorRange, now: Date, userScope: MonitorUserScope = .own) -> TrafficSeriesQuery {
        let to = Int64(now.timeIntervalSince1970)
        let (span, step): (Int64, Int64) = {
            switch range {
            case .fiveMinutes: (300, 10)
            case .hour: (3600, 60)
            case .day: (86_400, 600)
            case .week: (7 * 86_400, 3600)
            case .month: (30 * 86_400, 6 * 3600)
            case .year: (365 * 86_400, 3 * 86_400)
            case .all: (Int64(longestSeries), 30 * 86_400)
            }
        }()
        var query = TrafficSeriesQuery(dimension: .all, from: to - span, to: to, step: step)
        if userScope == .all { query.includeOtherUsers = true }
        return query
    }
}
