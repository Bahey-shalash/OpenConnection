import Foundation
import PolicyCore
import PolicyWire

/// What the monitor's Summary inspector counts in the connections shown.
public struct MonitorSummaryFacts {
    public let processes: Int
    public let domains: Int
    public let topProcesses: [MonitorRow]
    public let topDomains: [MonitorRow]
    public let unconfirmed: Int
    public let incoming: Int

    public init(records: [MonitorConnection]) {
        processes = Set(records.map(\.processPath)).count
        domains = Set(records.map { MonitorAggregator.domain(of: $0).key }).count
        topProcesses = Array(MonitorAggregator.rows(records, hierarchy: .process).prefix(3))
        topDomains = Array(MonitorAggregator.rows(records, hierarchy: .domain).prefix(3))
        unconfirmed = records.filter { $0.outcome == .unknown }.count
        incoming = records.filter { $0.direction == .incoming }.count
    }
}

extension [ChartPoint] {
    /// Whether these bars show traffic from before the time the service keeps single connections for, so that no list of them can be whole.
    /// A long bar that began before may hold only newer traffic: then the age of the oldest of `connections` tells.
    func reachesBehindConnections(_ connections: [MonitorConnection], now: Date) -> Bool {
        let kept = now.addingTimeInterval(-TimeInterval(TrafficWindow.connectionSeconds))
        let old = indices.prefix { self[$0].date < kept }.filter { self[$0].sent + self[$0].received > 0 || self[$0].denied > 0 }
        guard let last = old.last else { return false }
        if old.count > 1 || last + 1 < count && self[last + 1].date <= kept { return true }
        return connections.contains { $0.firstSeen < kept.addingTimeInterval(86_400) }
    }
}

extension Sequence where Element == MonitorConnection {
    /// Whether some of them were open before `range` began. The chart counts what was sent inside the range, and the inspectors all that these
    /// connections sent, so the two differ and the inspector has to say why.
    func beganBefore(_ range: MonitorRange, now: Date) -> Bool {
        range.seconds.map { seconds in contains { now.timeIntervalSince($0.firstSeen) > seconds } } ?? false
    }
}

/// What the monitor's place inspector adds up for the places clicked on the map.
public struct MonitorPlaceFacts {
    public let chosen: [GeoMarker]
    public let sent: UInt64
    public let received: UInt64
    public let connections: Int
    public let topProcesses: [MonitorRow]

    public init(markers: [GeoMarker], selection: Set<String>, records: [MonitorConnection]) {
        chosen = markers.filter { selection.contains($0.id) }
        sent = chosen.reduce(UInt64(0)) { $0 + $1.bytesOut }
        received = chosen.reduce(UInt64(0)) { $0 + $1.bytesIn }
        connections = chosen.reduce(0) { $0 + $1.connections }
        topProcesses = Array(MonitorAggregator.rows(records, hierarchy: .process).prefix(5))
    }

    /// The place's name, or how many places.
    public var title: String { chosen.count == 1 ? chosen[0].title : tr("%lld places", count: chosen.count) }
    public var isLocalNetwork: Bool { chosen.first?.location.kind == .localNetwork }
}

/// What the monitor's row inspector works out from a row and its connections.
public struct MonitorRowFacts {
    /// How many connections the details list before pointing at the log, how many addresses and ports the Server section lists,
    /// how many rules the Rules section lists and how many places.
    public static let shownConnections = 50, shownAddresses = 6, shownPorts = 12, shownRules = 12, shownPlaces = 8

    public let records: [MonitorConnection]
    /// Where the connections went, busiest first, with how many went there.
    public let places: [(name: String, count: Int)]
    /// The app, also for an "App via helper" row (whose subtitle is the helper).
    public let processPath: String?
    /// The program whose signature the inspector shows.
    public let signedPath: String?
    public let addresses: [String]
    public let ports: [UInt16]
    public let userIDs: Set<UInt32>
    private let row: MonitorRow

    @MainActor public init(row: MonitorRow, records: [MonitorConnection]) {
        self.row = row
        self.records = records
        places = Dictionary(grouping: records.compactMap { GeoMapModel.caption(for: $0.location) }, by: { $0 }).map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        let path = Set(records.map(\.processPath)).count == 1 ? records.first?.processPath : (row.level == .process ? row.subtitle : nil)
        processPath = path
        signedPath = row.via ?? path
        addresses = Array(Set(records.map(\.remoteAddress))).sorted()
        ports = Array(Set(records.compactMap(\.remotePort))).sorted()
        userIDs = Set(records.compactMap(\.userID))
    }

    public var shown: ArraySlice<MonitorConnection> { records.prefix(Self.shownConnections) }
    /// The second line of a connection in the Connection Details: protocol, direction, outcome and the time ("TCP · outgoing · allowed · 14:02"),
    /// with the day when that is not today.
    public static func detailLine(_ c: MonitorConnection) -> String {
        let facts = [c.transport?.uppercased(), c.direction.map { tr($0.rawValue) }, tr(c.outcome.rawValue)].compactMap { $0 }.joined(separator: " · ")
        let isOfToday = Calendar.current.isDateInToday(c.lastSeen)
        return facts + " · " + c.lastSeen.formatted(date: isOfToday ? .omitted : .abbreviated, time: .shortened)
    }
    /// The addresses, cut off with "…" when there are many.
    public var addressText: String {
        addresses.prefix(Self.shownAddresses).joined(separator: "\n") + (addresses.count > Self.shownAddresses ? "\n…" : "")
    }
    public var portText: String { ports.prefix(Self.shownPorts).map(String.init).joined(separator: ", ") + (ports.count > Self.shownPorts ? " …" : "") }

    /// The rules that decided these connections and the rules written for this program, then the deciding rules that no longer exist.
    /// `signatures` and `seen` are by path, for the app and the helper.
    func rules(from all: RuleList, signatures: [String: CodeSignatureInfo] = [:], seen: [String: SeenProgram] = [:]) -> (rules: [Rule], missing: [String]) {
        let deciding = Set(records.compactMap(\.ruleID))
        // Only a rule kept whole can name a program, by its path or by the signature of the app at it.
        let app = processPath.map { AppSubject.of($0, seen: seen[$0]) { signatures[$0] } }
        let helper = row.via.map { AppSubject.of($0, seen: seen[$0]) { signatures[$0] } }
        let own = all.individual.filter { r in
            app?.isNamed(by: r.process) == true
                && (r.helper == nil || helper.map { $0.isNamed(by: r.helper) } ?? true)
        }
        let found = all.rules(withIDs: deciding.union(own.map(\.id))).filter { !$0.isWaitingProposal }
        // Of two that go together the first stands for both.
        let rules = all.rules(withIDs: Set(found.map { all.isSecond($0.id) ? RulePair.first(of: $0.id) : $0.id }))
        return (Array(rules), Array(deciding.subtracting(found.map(\.id))).sorted())
    }
}

extension MonitorRow {
    /// What happened at the time: all allowed, all denied, or mixed (nil).
    public var uniformOutcome: Bool? { denied == 0 && allowed > 0 ? true : allowed == 0 && denied > 0 ? false : nil }
}

/// The connection log's grouping: newest first, by day.
public enum MonitorLog {
    public struct Day: Sendable {
        public let day: Date
        public var items: [MonitorConnection]
    }
    public static func days(_ entries: [MonitorConnection], calendar: Calendar = .current) -> [Day] {
        var out: [Day] = []
        for c in entries {
            let d = calendar.startOfDay(for: c.lastSeen)
            if let i = out.indices.last, out[i].day == d { out[i].items.append(c) } else { out.append(Day(day: d, items: [c])) }
        }
        return out
    }
    public static func domainCount(_ entries: [MonitorConnection]) -> Int { Set(entries.map { MonitorAggregator.domain(of: $0).key }).count }
    public static func dayTitle(_ day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return tr("Today") }
        if calendar.isDateInYesterday(day) { return tr("Yesterday") }
        return day.formatted(date: .complete, time: .omitted)
    }
}
