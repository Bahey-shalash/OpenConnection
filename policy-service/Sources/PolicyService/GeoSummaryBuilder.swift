import Foundation
import PolicyCore
import PolicyWire

/// Groups connection rows, or destination pairs, by country or place for the world map (SRP-SVC-09). Pure: the hub reads them
/// and hands them here; this decides each one's group and sums it.
struct GeoSummaryBuilder {
    /// The map reads at most this many rows (or pairs); a summary over more is marked truncated.
    static let rowLimit = 20_000

    let groupBy: TrafficGeoSummaryQuery.GroupBy
    /// Whether a geolocation database is loaded: without one, rows outside the local network have no place and are left out.
    let databaseAvailable: Bool
    private var groups: [String: TrafficGeoGroup] = [:]

    init(groupBy: TrafficGeoSummaryQuery.GroupBy, databaseAvailable: Bool) {
        self.groupBy = groupBy
        self.databaseAvailable = databaseAvailable
    }

    mutating func add(_ rows: [TrafficConnectionRow]) {
        for row in rows {
            count(
                row.location, connections: 1, active: row.closedAt == nil ? 1 : 0, allowed: row.outcome == .allowed ? 1 : 0,
                denied: row.outcome == .denied ? 1 : 0,
                bytesIn: row.bytesIn, bytesOut: row.bytesOut, lastSeen: row.lastSeen)
        }
    }

    /// Adds destination pairs, for a window longer than the rows are kept: each pair counts its whole record at the place of its latest
    /// address, and none is active, because only a row can be.
    mutating func add(_ pairs: [TrafficDestinationRow]) {
        for pair in pairs {
            count(
                pair.location, connections: Int(clamping: pair.connections), active: 0, allowed: Int(clamping: pair.allowed),
                denied: Int(clamping: pair.denied),
                bytesIn: pair.bytesIn, bytesOut: pair.bytesOut, lastSeen: pair.lastSeen)
        }
    }

    private mutating func count(
        _ place: TrafficLocation?, connections: Int, active: Int, allowed: Int, denied: Int, bytesIn: UInt64, bytesOut: UInt64, lastSeen: Int64
    ) {
        guard let location = place ?? (databaseAvailable ? .unknown : nil) else { return }
        let key: String
        switch location.kind {
        case .localNetwork: key = "local"
        case .unknown: key = "unknown"
        case .located:
            let country = location.countryCode ?? "??"
            key = groupBy == .country ? country : "\(country)|\(location.region ?? "")|\(location.city ?? "")"
        }
        var group =
            groups[key]
            ?? TrafficGeoGroup(
                key: key, location: Self.groupLocation(location, by: groupBy), connections: 0, activeConnections: 0, allowed: 0, denied: 0, bytesIn: 0,
                bytesOut: 0, lastSeen: 0)
        group.connections = Self.sum(group.connections, connections)
        group.activeConnections = Self.sum(group.activeConnections, active)
        group.allowed = Self.sum(group.allowed, allowed)
        group.denied = Self.sum(group.denied, denied)
        group.bytesIn = Self.sum(group.bytesIn, bytesIn)
        group.bytesOut = Self.sum(group.bytesOut, bytesOut)
        group.lastSeen = max(group.lastSeen, lastSeen)
        groups[key] = group
    }

    /// The sum of two counts, or the largest number when it does not fit: the counters behind them saturate as well.
    private static func sum<Count: FixedWidthInteger>(_ a: Count, _ b: Count) -> Count {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    /// The groups by bytes, then connections, then key, at most `limit` of them.
    func summary(windowSeconds: Int64, limit: Int, truncated: Bool, geo: (any GeoLocationProviding)?) -> TrafficGeoSummary {
        let ordered = groups.values.sorted {
            (Self.sum($0.bytesIn, $0.bytesOut), $0.connections, $1.key) > (Self.sum($1.bytesIn, $1.bytesOut), $1.connections, $0.key)
        }
        return TrafficGeoSummary(
            windowSeconds: windowSeconds, groupBy: groupBy, groups: Array(ordered.prefix(limit)),
            totalConnections: groups.values.reduce(0) { Self.sum($0, $1.connections) },
            truncated: truncated, databaseAvailable: geo != nil, attribution: geo?.attribution, attributionURL: geo?.attributionURL)
    }

    /// Country groups keep the country only (no city or coordinates of whichever row came first).
    private static func groupLocation(_ location: TrafficLocation, by: TrafficGeoSummaryQuery.GroupBy) -> TrafficLocation {
        guard location.kind == .located, by == .country else { return location }
        return TrafficLocation(kind: .located, countryCode: location.countryCode, continentCode: location.continentCode)
    }

    /// The place of a row's address: the local network, the database's answer, or "unknown"; nil without a database.
    static func location(for address: String?, using geo: (any GeoLocationProviding)?, cache: inout [String: TrafficLocation?]) -> TrafficLocation? {
        guard let address, !address.isEmpty else { return geo == nil ? nil : .unknown }
        if LocalAddress.isLocal(address) { return .local }
        guard let geo else { return nil }
        if let known = cache[address] { return known }
        let found = geo.location(forAddress: address) ?? .unknown
        cache[address] = .some(found)
        return found
    }
}
