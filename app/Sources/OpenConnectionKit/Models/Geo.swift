import Clocks
import Foundation
import Observation
import PolicyWire
import AgentClient

/// Attribution the licence of the location data requires wherever the data is shown (CC BY 4.0).
public enum GeoAttribution {
    public static let text = "IP Geolocation by DB-IP"
    public static let url = URL(string: "https://db-ip.com")!
    public static let licenseURL = URL(string: "https://creativecommons.org/licenses/by/4.0/")!
}

/// One place on the map, or one of the groups that have no coordinates.
public struct GeoMarker: Identifiable, Equatable, Sendable {
    public var id: String
    public var location: TrafficLocation
    public var title: String
    public var connections: Int
    public var active: Int
    public var allowed: Int
    public var denied: Int
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var lastSeen: Date
    public var bytes: UInt64 { bytesIn + bytesOut }
    public var latitude: Double? { location.kind == .located ? location.latitude : nil }
    public var longitude: Double? { location.kind == .located ? location.longitude : nil }
    public var isPlaced: Bool { latitude != nil && longitude != nil }
    /// Every connection here was denied.
    public var onlyDenied: Bool { denied > 0 && allowed == 0 }
}

/// What makes two locations one place: the city, as the service groups them. The database knows a city by several coordinates, so two servers in
/// one city are at different ones.
struct PlaceKey: Hashable, Sendable {
    let kind: TrafficLocation.Kind
    var country, region, city: String?
}
extension TrafficLocation {
    var place: PlaceKey {
        kind == .located ? PlaceKey(kind: kind, country: countryCode ?? "??", region: region ?? "", city: city ?? "") : PlaceKey(kind: kind)
    }
}

/// Where connections went, from the service's `trafficGeoSummary`, for the Network Monitor's map.
@MainActor @Observable public final class GeoMapModel {
    public var source: (any TrafficSource)?
    public private(set) var summary: TrafficGeoSummary?
    public private(set) var status = tr("The map shows where connections went once the background service is connected.")
    /// Not observed: no view shows it, and the poll sets it every few seconds.
    @ObservationIgnored public private(set) var busy = false
    /// Group keys the user selected on the map or in the list. The connection list shows only these places.
    public private(set) var selection: Set<String> = []
    /// The place each picked key stands for, noted when it is picked: a filter takes its marker away and `rest` the service's groups, and the
    /// pick must hold through both.
    @ObservationIgnored private var pickedPlaces: [String: PlaceKey] = [:]
    /// The map panel is shown.
    public var visible = false
    public var clock: any WallClock

    public init(clock: any WallClock = SystemClock()) { self.clock = clock }

    public var attribution: String { summary?.attribution ?? GeoAttribution.text }
    public var attributionURL: URL { summary?.attributionURL.flatMap(URL.init(string:)) ?? GeoAttribution.url }
    public var databaseAvailable: Bool { summary?.databaseAvailable ?? false }

    /// The connections that a filter leaves over, or nil without one. The places and the numbers on the map are then worked out from them.
    @ObservationIgnored var narrowed: () -> [MonitorConnection]? = { nil }
    /// Whether older connections than these were left out.
    @ObservationIgnored var isCut: () -> Bool = { false }

    /// The places, sorted and split the ways the map asks for them.
    private struct Places {
        let all: [GeoMarker], placed: [GeoMarker], unplaced: [GeoMarker], maximumBytes: UInt64, byID: [String: GeoMarker]
        init(_ all: [GeoMarker]) {
            self.all = all
            placed = all.filter(\.isPlaced)
            unplaced = all.filter { !$0.isPlaced }
            maximumBytes = placed.map(\.bytes).max() ?? 0
            byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
    @ObservationIgnored private let keptPlaces = Kept<Bool, Places>()
    private var places: Places { keptPlaces.value { Places(workedOutMarkers()) } }
    /// How often the places were worked out. For tests.
    var timesWorkedOut: Int { keptPlaces.timesWorkedOut }

    public var markers: [GeoMarker] { places.all }
    private func workedOutMarkers() -> [GeoMarker] {
        if let narrowed = narrowed() { return Self.markers(of: narrowed, databaseAvailable: databaseAvailable) }
        return (summary?.groups ?? []).map { g in
            GeoMarker(
                id: g.key, location: g.location, title: Self.title(for: g.location), connections: g.connections, active: g.activeConnections,
                allowed: g.allowed, denied: g.denied,
                bytesIn: g.bytesIn, bytesOut: g.bytesOut, lastSeen: Date(timeIntervalSince1970: TimeInterval(g.lastSeen)))
        }.sorted(by: Self.isBusier)
    }
    private static func isBusier(_ a: GeoMarker, _ b: GeoMarker) -> Bool { a.bytes != b.bytes ? a.bytes > b.bytes : a.title < b.title }
    /// The service's groups, from single connections. The keys are the service's too, so a picked place stays picked when a filter comes.
    static func markers(of connections: [MonitorConnection], databaseAvailable: Bool) -> [GeoMarker] {
        let known = connections.compactMap { c in (c.location ?? (databaseAvailable ? .unknown : nil)).map { (location: $0, connection: c) } }
        return Dictionary(grouping: known, by: \.location.place).values.compactMap { group in
            guard let place = group.first?.location else { return nil }
            let those = group.map(\.connection)
            return GeoMarker(
                id: key(of: place), location: place, title: title(for: place), connections: those.count, active: those.filter { !$0.closed }.count,
                allowed: those.filter { $0.outcome == .allowed }.count, denied: those.filter { $0.outcome == .denied }.count,
                bytesIn: those.reduce(0) { $0 + $1.received }, bytesOut: those.reduce(0) { $0 + $1.sent }, lastSeen: those.map(\.lastSeen).max() ?? .distantPast
            )
        }.sorted(by: isBusier)
    }
    private static func key(of place: TrafficLocation) -> String {
        switch place.kind {
        case .localNetwork: "local"
        case .unknown: "unknown"
        case .located: "\(place.countryCode ?? "??")|\(place.region ?? "")|\(place.city ?? "")"
        }
    }
    /// The line under the map: how many connections it shows, and what it could not tell.
    public var caption: String {
        guard summary != nil, let narrowed = narrowed() else { return status }
        let text = tr("%lld connections", count: narrowed.count)
        return isCut() ? text + ". " + tr("Only the most recent connections were examined.") : text
    }
    /// Places with coordinates, drawn on the map.
    public var placed: [GeoMarker] { places.placed }
    /// Local network and unknown places: listed beside the map, not drawn.
    public var unplaced: [GeoMarker] { places.unplaced }
    /// No pin at all. The Local Network has one too, which stands at this Mac or at the edge.
    var showsNothing: Bool { places.all.isEmpty }
    public var maximumBytes: UInt64 { places.maximumBytes }
    func place(_ id: String) -> GeoMarker? { places.byID[id] }

    /// The places the user selected, for filtering connection rows.
    var selectedPlaces: Set<PlaceKey> {
        Set(selection.compactMap { pickedPlaces[$0] ?? place($0)?.location.place })
    }
    public var hasSelection: Bool { !selection.isEmpty }
    public func toggle(_ id: String, extend: Bool = false) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            if !extend { selection = [] }
            pickedPlaces[id] = place(id)?.location.place
            selection.insert(id)
        }
    }
    public func clearSelection() { selection = [] }
    /// No window is open: the places are fetched again for the next map. The picked ones stay picked.
    func rest() { summary = nil }

    /// Marker radius in points: the area follows the bytes, within limits, and a place with no bytes still shows.
    public nonisolated static func radius(bytes: UInt64, maximum: UInt64, smallest: Double = 7, largest: Double = 30) -> Double {
        guard maximum > 0, bytes > 0 else { return smallest }
        return smallest + (largest - smallest) * (Double(bytes) / Double(maximum)).squareRoot()
    }
    public static func title(for location: TrafficLocation) -> String {
        switch location.kind {
        case .localNetwork: return tr("Local Network")
        case .unknown: return tr("Unknown Location")
        case .located:
            let country = location.countryCode.flatMap { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
            return [location.city, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }
    /// "Berlin, Germany" for a connection row, or nil when the service sent no location.
    public static func caption(for location: TrafficLocation?) -> String? {
        guard let location else { return nil }
        let t = title(for: location)
        return t.isEmpty ? tr("Unknown Location") : t
    }

    /// Window in seconds for the monitor's time range. "All time" is the service's longest window, 1,000 years.
    public static func windowSeconds(for range: MonitorRange) -> Int64 { range.seconds.map { Int64($0) } ?? TrafficWindow.maximumSeconds }

    /// `keepsSelection` is for a summary of another range than the Map's: what it lacks is still there for the Map.
    public func refresh(range: MonitorRange, userScope: MonitorUserScope, keepsSelection: Bool = false) async {
        guard let source, !busy else { return }
        busy = true
        defer { busy = false }
        var query = TrafficGeoSummaryQuery(windowSeconds: Self.windowSeconds(for: range), groupBy: .location, limit: 500)
        if userScope == .all { query.includeOtherUsers = true }
        do {
            let result = try await source.geoSummary(query)
            // Only what changed is set. The map polls every few seconds, and setting the same places again made MapKit draw them again.
            if result != summary { summary = result }
            let kept = keepsSelection ? selection : selection.filter { key in result.groups.contains { $0.key == key } }
            if kept != selection { selection = kept }
            let text = Self.statusText(result)
            if text != status { status = text }
        } catch {
            status = tr("The location summary could not be read: %@", errorText(error))
        }
    }
    static func statusText(_ s: TrafficGeoSummary) -> String {
        let text = tr("%lld connections", count: s.totalConnections)
        var notes: [String] = []
        if !s.databaseAvailable { notes.append(tr("The service has no location database, so only the local network can be told apart.")) }
        if s.truncated { notes.append(tr("Only the most recent connections were examined.")) }
        // The places come by traffic and up to a limit: the last ones are those where everything was blocked.
        if s.groups.reduce(0, { $0 + $1.connections }) < s.totalConnections {
            notes.append(tr("Only the %lld places with the most traffic are shown.", s.groups.count))
        }
        return notes.isEmpty ? text : text + ". " + notes.joined(separator: " ")
    }
}

extension TrafficSource {
    public func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        throw StoreError.invalid(tr("The service does not offer a location summary."))
    }
}
