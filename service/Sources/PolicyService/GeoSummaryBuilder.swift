import Foundation
import PolicyCore
import PolicyWire

/// Groups connection rows by country or place for the world map (SRP-SVC-09). Pure: the hub pages through the rows and hands
/// them here; this decides each row's group and sums it.
struct GeoSummaryBuilder {
    /// The map reads at most this many rows; a summary over more is marked truncated.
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
            guard let location = row.location ?? (databaseAvailable ? .unknown : nil) else { continue }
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
            group.connections += 1
            if row.closedAt == nil { group.activeConnections += 1 }
            if row.outcome == .allowed { group.allowed += 1 } else if row.outcome == .denied { group.denied += 1 }
            group.bytesIn += row.bytesIn
            group.bytesOut += row.bytesOut
            group.lastSeen = max(group.lastSeen, row.lastSeen)
            groups[key] = group
        }
    }

    /// The groups by bytes, then connections, then key, at most `limit` of them.
    func summary(windowSeconds: Int64, limit: Int, truncated: Bool, geo: (any GeoLocationProviding)?) -> TrafficGeoSummary {
        let ordered = groups.values.sorted { ($0.bytesIn + $0.bytesOut, $0.connections, $1.key) > ($1.bytesIn + $1.bytesOut, $1.connections, $0.key) }
        return TrafficGeoSummary(
            windowSeconds: windowSeconds, groupBy: groupBy, groups: Array(ordered.prefix(limit)),
            totalConnections: groups.values.reduce(0) { $0 + $1.connections },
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
