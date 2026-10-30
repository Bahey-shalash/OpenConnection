import Foundation
import PolicyCore
import PolicyWire

// World-map data: the host's lookup seam. The grouping is `GeoSummaryBuilder`; the wire types are in PolicyWire (`TrafficGeoWire.swift`).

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
