import Foundation
import PolicyCore
import PolicyWire

// World-map data: the host's lookup seam and the per-place summary. The wire types are in PolicyWire (`TrafficGeoWire.swift`).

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
