import Foundation
import Darwin

// World-map data. Original design on top of vendor evidence (private research notes section 1): the vendor Monitor
// resolves a connection's address to country, city and coordinates locally, from a database file, and draws sites and lines.
// Here the service does the lookup (`GeoLocationProviding`, implemented by the daemon over the `GeoLookup` package) and exposes the
// result on traffic connection rows and as a per-place summary. The service never contacts a geolocation service.

/// Where a connection's remote end is. Wire type; independent of the lookup package so clients need only this module.
public struct TrafficLocation: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The database knows the place.
        case located
        /// A private, loopback or link-local address: "Local Network" on the vendor's map. Decided from the address alone.
        case localNetwork
        /// Not in the database, or the database marks the range unknown ("Unknown Location").
        case unknown
    }
    public var kind: Kind
    /// ISO 3166-1 alpha-2, for `located`.
    public var countryCode: String?
    public var continentCode: String?
    public var region: String?
    public var city: String?
    public var latitude: Double?
    public var longitude: Double?
    public init(
        kind: Kind, countryCode: String? = nil, continentCode: String? = nil, region: String? = nil, city: String? = nil, latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.kind = kind
        self.countryCode = countryCode
        self.continentCode = continentCode
        self.region = region
        self.city = city
        self.latitude = latitude
        self.longitude = longitude
    }
    public static let local = TrafficLocation(kind: .localNetwork)
    public static let unknown = TrafficLocation(kind: .unknown)
}

/// Supplied by the host. `nil` means "no database": rows then carry no location except local-network addresses.
public protocol GeoLocationProviding: Sendable {
    /// A `located` place, or nil when the address has none in the database.
    func location(forAddress address: String) -> TrafficLocation?
    /// Text the data's licence requires next to any display of it (CC BY 4.0). Shown by clients under the map.
    var attribution: String? { get }
    var attributionURL: String? { get }
}
public extension GeoLocationProviding {
    var attribution: String? { nil }
    var attributionURL: String? { nil }
}

/// Addresses that never leave the local network or machine.
public enum LocalAddress {
    public static func isLocal(_ text: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        if text.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return isLocal4(UInt32(bigEndian: v4.s_addr)) }
        if text.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xff, b[11] == 0xff {
                return isLocal4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
            }
            if b[0..<15].allSatisfy({ $0 == 0 }), b[15] <= 1 { return true }  // :: and ::1
            if b[0] & 0xfe == 0xfc { return true }  // fc00::/7 unique local
            if b[0] == 0xfe, b[1] & 0xc0 == 0x80 { return true }  // fe80::/10 link local
            if b[0] == 0xff { return true }  // multicast
            return false
        }
        return false
    }
    private static func isLocal4(_ a: UInt32) -> Bool {
        let o1 = a >> 24
        let o2 = (a >> 16) & 255
        return o1 == 10 || o1 == 127 || o1 == 0 || (o1 == 172 && (16...31).contains(o2)) || (o1 == 192 && o2 == 168) || (o1 == 169 && o2 == 254)
            || (o1 == 100 && (64...127).contains(o2)) || o1 >= 224
    }
}

public struct TrafficGeoSummaryQuery: Codable, Equatable, Sendable {
    public enum GroupBy: String, Codable, Sendable { case country, location }
    /// Connections seen within the last `windowSeconds` (1...2,592,000; default 3600).
    public var windowSeconds: Int64? = 3600
    /// `country`: one group per country. `location`: one per place (country, region, city), which is what the map draws.
    public var groupBy: GroupBy = .location
    public var outcome: String? = nil  // "allowed" | "denied"
    public var activeOnly: Bool? = nil
    public var process: String? = nil
    /// 1...2000, default 500. Groups are ordered by total bytes, then connections.
    public var limit: Int = 500
    /// Same rule as `TrafficConnectionsQuery.includeOtherUsers`.
    public var includeOtherUsers: Bool? = nil
    public init(windowSeconds: Int64? = 3600, groupBy: GroupBy = .location, limit: Int = 500) {
        self.windowSeconds = windowSeconds
        self.groupBy = groupBy
        self.limit = limit
    }
}

public struct TrafficGeoGroup: Codable, Equatable, Sendable {
    /// Stable key: the country code, or `CC|region|city` for places; `local` and `unknown` for the two special groups.
    public var key: String
    public var location: TrafficLocation
    public var connections: Int
    public var activeConnections: Int
    public var allowed: Int
    public var denied: Int
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var lastSeen: Int64
}

public struct TrafficGeoSummary: Codable, Equatable, Sendable {
    public var windowSeconds: Int64
    public var groupBy: TrafficGeoSummaryQuery.GroupBy
    public var groups: [TrafficGeoGroup]
    public var totalConnections: Int
    /// True when more connections matched than the service examines (20,000); the groups then cover the most recent ones.
    public var truncated: Bool
    /// False when the host has no geolocation database: only local-network groups can appear.
    public var databaseAvailable: Bool
    public var attribution: String?
    public var attributionURL: String?
}

extension TrafficStatsHub {
    static let geoRowLimit = 20_000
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
