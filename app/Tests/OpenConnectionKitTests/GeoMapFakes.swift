import AgentClient
import Foundation
import PolicyService
import PolicyWire
import PortsTestSupport
@testable import OpenConnectionKit

/// Places, markers and geo summaries for the map suites (`GeoMapModelTests`, `GeoMapFocusTests`, `GeoPlaceTextTests`, `GeoMapViewTests`).
enum GeoMapFakes {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// One group of a geo summary as the service sends it.
    static func group(
        _ key: String, kind: String = "located", country: String? = nil, city: String? = nil, lat: Double? = nil, lon: Double? = nil, connections: Int = 1,
        denied: Int = 0, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0
    ) -> [String: Any] {
        var loc: [String: Any] = ["kind": kind]
        if let country { loc["countryCode"] = country }
        if let city { loc["city"] = city }
        if let lat { loc["latitude"] = lat }
        if let lon { loc["longitude"] = lon }
        return [
            "key": key, "location": loc, "connections": connections, "activeConnections": 0, "allowed": connections - denied, "denied": denied,
            "bytesIn": bytesIn, "bytesOut": bytesOut, "lastSeen": Int64(now.timeIntervalSince1970)
        ]
    }

    static func summary(_ groups: [[String: Any]], database: Bool = true, truncated: Bool = false, connections: Int? = nil) throws -> TrafficGeoSummary {
        try FakeBackend.decode([
            "windowSeconds": 3600, "groupBy": "location", "groups": groups, "totalConnections": connections ?? groups.count, "truncated": truncated,
            "databaseAvailable": database, "attribution": "IP Geolocation by DB-IP", "attributionURL": "https://db-ip.com"
        ])
    }

    /// Berlin, Ashburn (only denied), the local network and an unknown place.
    static func standard() throws -> TrafficGeoSummary {
        try summary([
            group("DE||Berlin", country: "DE", city: "Berlin", lat: 52.5, lon: 13.4, connections: 3, bytesIn: 9_000, bytesOut: 1_000),
            group("US||Ashburn", country: "US", city: "Ashburn", lat: 39.0, lon: -77.5, connections: 2, denied: 2, bytesIn: 400, bytesOut: 100),
            group("local", kind: "localNetwork", connections: 4, bytesIn: 50),
            group("unknown", kind: "unknown")
        ])
    }

    /// A located place with a title, for the focus and text suites.
    static func place(_ id: String, bytes: UInt64 = 1, active: Int = 0, connections: Int = 1, denied: Int = 0, city: String? = nil) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", city: city ?? id, latitude: 1, longitude: 2), title: "Title \(id)",
            connections: connections, active: active, allowed: connections - denied, denied: denied, bytesIn: bytes, bytesOut: 0,
            lastSeen: Date(timeIntervalSince1970: 0))
    }
}
