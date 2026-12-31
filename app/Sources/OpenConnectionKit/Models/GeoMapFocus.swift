import Foundation
import PolicyWire

/// Which places of the map matter right now, and the words on their pins. The map draws what this says: the selected row's places, else the
/// pins that were clicked, else every place.
struct GeoMapFocus {
    /// How many places keep a thick arc and a pill with a selection, and without one how many busy places get an arc and how many a pill.
    static let selectedArcLimit = 40, selectedPillLimit = 12, idleArcLimit = 3, idlePillLimit = 8
    /// How many places get a thin arc.
    static let thinArcLimit = 150

    /// Places with coordinates, busiest first.
    let placed: [GeoMarker]
    /// The places of the row selected in the connection list.
    let highlighted: Set<TrafficLocation>
    /// The keys of the pins that were clicked.
    let selection: Set<String>
    /// The selected row is a domain, host or address rather than a program: the camera goes closer.
    let closeUp: Bool
    /// The places that had a connection open a moment ago (`GeoMapModel.live`).
    var live: Set<String> = []

    var highlightedMarkers: [GeoMarker] { highlighted.isEmpty ? [] : placed.filter { highlighted.contains($0.location) } }
    var selectedMarkers: [GeoMarker] { placed.filter { selection.contains($0.id) } }
    /// The places that matter right now: the selected row's, else the pins that were clicked, else every place.
    var focus: [GeoMarker] {
        if !highlightedMarkers.isEmpty { return highlightedMarkers }
        if !selectedMarkers.isEmpty { return selectedMarkers }
        return placed
    }
    var hasFocus: Bool { !highlightedMarkers.isEmpty || !selectedMarkers.isEmpty }
    /// The places whose arcs are drawn thick and bright: the focus, or with no selection the busiest places with a connection open now or a
    /// moment ago.
    var strongTargets: [GeoMarker] {
        hasFocus ? Array(focus.prefix(Self.selectedArcLimit)) : Array(placed.filter { $0.active > 0 || live.contains($0.id) }.prefix(Self.idleArcLimit))
    }
    /// The places that get a thin pale arc: the busiest ones up to the limit. Those with a thick arc keep it underneath, where it cannot be seen, so
    /// that a connection that opens or ends draws one line and not all of them.
    var thinTargets: ArraySlice<GeoMarker> { placed.prefix(Self.thinArcLimit) }
    /// How many places show their name.
    var nameLimit: Int { hasFocus ? Self.selectedPillLimit : Self.idlePillLimit }
    /// The places whose name is worth showing, most important first. More than the limit, because not every name finds room.
    var nameCandidates: [GeoMarker] { Array(focus.prefix(nameLimit * 3)) }
    /// Changes with the selection: the camera goes to it.
    var focusKey: String { hasFocus ? focus.map(\.id).sorted().joined(separator: ",") + (closeUp ? "|close" : "") : "" }
    /// Changes as places come and go with the traffic: the camera follows them until it is moved by hand.
    var placesKey: String { hasFocus ? "" : placed.map(\.id).sorted().joined(separator: ",") }
}

/// The words on a place's pin, pill, tooltip and list row.
enum GeoPlaceText {
    /// The pill over a pin: the city, or the place's title when it has none.
    static func pillCaption(_ place: GeoMarker) -> String { place.location.city ?? place.title }
    /// "3 connections".
    static func connections(_ place: GeoMarker) -> String { tr("%lld connections", count: place.connections) }
    /// The tooltip of a pin or a docked pill: "Berlin, Germany: 3 connections, 1.2 MB".
    static func help(_ place: GeoMarker, bytes: String) -> String { tr("%@: %@, %@", place.title, connections(place), bytes) }
    /// What a screen reader says for a pin: "Berlin, Germany, 3 connections, 1 blocked, 1.2 MB". The colour of the ring says nothing to it.
    static func accessibilityLabel(_ place: GeoMarker, bytes: String) -> String { tr("%@, %@, %@", place.title, rowDetail(place), bytes) }
    /// The second line of a row in the places list: the connections and, when some were denied, how many.
    static func rowDetail(_ place: GeoMarker) -> String {
        place.denied > 0 ? tr("%@, %@", connections(place), tr("%lld blocked", place.denied)) : connections(place)
    }
}
