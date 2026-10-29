import Foundation
import PolicyCore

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

/// Addresses the map and the connection rows label "Local Network": exactly the addresses a "Local Network" rule matches by its
/// built-in set (BUG-SVC-04). The answer comes from `PolicyEngine` itself, so the label cannot drift from the engine's definition.
/// The user's additional local ranges are not part of it.
public enum LocalAddress {
    /// One engine with a single "Local Network" rule. `evaluate` is mutating (Once rules), so calls are serialized.
    private final class Classifier: @unchecked Sendable {
        private let lock = NSLock()
        private var engine: PolicyEngine?
        init() {
            engine = try? PolicyEngine(policy: Policy(rules: [Rule(id: "local-network", action: .allow, destination: Destination(.localNetwork))]))
        }
        func isLocal(_ address: String) -> Bool {
            // The one rule has no lifetime, so the time is never read.
            let flow = Flow(
                id: "", process: ProcessIdentity(path: "/"), userID: 0, direction: .outgoing, transport: .tcp, remoteAddress: address,
                timestamp: .distantPast)
            return lock.withLock { engine?.evaluate(flow).ruleID == "local-network" }
        }
    }
    private static let classifier = Classifier()
    public static func isLocal(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return classifier.isLocal(text)
    }
}

public struct TrafficGeoSummaryQuery: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public enum GroupBy: String, Codable, Sendable { case country, location }
    /// Connections seen within the last `windowSeconds` (1...2,592,000; default 3600).
    public var windowSeconds: Int64? = 3600
    /// `country`: one group per country. `location`: one per place (country, region, city), which is what the map draws.
    public var groupBy: GroupBy = .location
    /// `allowed` or `denied`; another value is refused.
    public var outcome: TrafficOutcome? = nil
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
    public init(
        key: String, location: TrafficLocation, connections: Int, activeConnections: Int, allowed: Int, denied: Int, bytesIn: UInt64, bytesOut: UInt64,
        lastSeen: Int64
    ) {
        self.key = key
        self.location = location
        self.connections = connections
        self.activeConnections = activeConnections
        self.allowed = allowed
        self.denied = denied
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.lastSeen = lastSeen
    }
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
    public init(
        windowSeconds: Int64, groupBy: TrafficGeoSummaryQuery.GroupBy, groups: [TrafficGeoGroup], totalConnections: Int, truncated: Bool,
        databaseAvailable: Bool, attribution: String? = nil, attributionURL: String? = nil
    ) {
        self.windowSeconds = windowSeconds
        self.groupBy = groupBy
        self.groups = groups
        self.totalConnections = totalConnections
        self.truncated = truncated
        self.databaseAvailable = databaseAvailable
        self.attribution = attribution
        self.attributionURL = attributionURL
    }
}
