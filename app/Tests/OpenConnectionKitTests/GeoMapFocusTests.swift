import Foundation
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// Which places of the map get thick arcs, thin arcs and pills, and what changes the camera.
struct GeoMapFocusTests {
    private func place(_ id: String) -> GeoMarker { GeoMapFakes.place(id) }
    private func focus(_ placed: [GeoMarker], highlighted: Set<TrafficLocation> = [], selection: Set<String> = [], closeUp: Bool = false) -> GeoMapFocus {
        GeoMapFocus(placed: placed, highlighted: highlighted, selection: selection, closeUp: closeUp)
    }
    private func busy(_ i: Int) -> GeoMarker {
        let location = TrafficLocation(kind: .located, countryCode: "XX", city: "c\(i)", latitude: Double(i % 80), longitude: Double(i))
        let bytes = UInt64(1000 - i)
        return GeoMarker(
            id: "p\(i)", location: location, title: "t\(i)", connections: 1, active: i < 5 ? 1 : 0, allowed: 1, denied: 0, bytesIn: bytes, bytesOut: 0,
            lastSeen: Date(timeIntervalSince1970: 0))
    }
    private var many: [GeoMarker] { (0..<200).map(busy) }

    @Test("with no selection the three busiest places with a connection open get thick arcs and eight get a name")
    func withNoSelectionTheThreeBusiestOpenPlacesGetThickArcsAndEightGetAName() {
        let f = focus(many)
        #expect(!f.hasFocus)
        #expect(f.focus.count == 200, "every place is in focus")
        #expect(f.strongTargets.map(\.id) == ["p0", "p1", "p2"], "only places with a connection open now, three at most")
        #expect(f.nameLimit == 8)
        #expect(f.nameCandidates.map(\.id) == (0..<24).map { "p\($0)" }, "the busiest first, and some to spare for names that find no room")
        let limits: [Int] = [GeoMapFocus.idleArcLimit, GeoMapFocus.idlePillLimit]
        #expect(limits == [3, 8])
    }

    @Test("thin arcs go to the first hundred and fifty places, also under the thick ones")
    func thinArcsGoToTheFirstHundredAndFiftyPlaces() {
        let f = focus(many)
        #expect(f.thinTargets.count == 150)
        #expect(f.thinTargets.map(\.id) == focus(many, selection: ["p7"]).thinTargets.map(\.id), "whichever are thick")
        #expect(!f.thinTargets.contains { $0.id == "p150" }, "the 151st place gets no thin arc")
    }

    @Test("a place whose connection ended a moment ago keeps its thick arc")
    func aPlaceThatWasJustBusyKeepsItsArc() {
        let f = GeoMapFocus(placed: many, highlighted: [], selection: [], closeUp: false, live: ["p1", "p9", "gone"])
        #expect(f.strongTargets.map(\.id) == ["p0", "p1", "p2"])
        let quiet = GeoMapFocus(placed: Array(many.dropFirst(5)), highlighted: [], selection: [], closeUp: false, live: ["p1", "p9", "gone"])
        #expect(quiet.strongTargets.map(\.id) == ["p9"])
    }

    @Test("a selection is framed with up to forty thick arcs and twelve names")
    func selectionIsFramedWithUpToFortyThickArcsAndTwelveNames() {
        let f = focus(many, selection: Set(many.prefix(50).map(\.id)))
        #expect(f.hasFocus)
        #expect(f.focus.count == 50)
        #expect(f.strongTargets.count == 40)
        #expect(f.nameLimit == 12)
    }

    @Test("a selected row outranks clicked pins, and flying to it needs its places on the map")
    func selectedRowOutranksClickedPinsAndFlyingToItNeedsItsPlacesOnTheMap() {
        let a = place("a")
        let b = place("b")
        let row = focus([a, b], highlighted: [a.location], selection: ["b"])
        #expect(row.focus.map(\.id) == ["a"], "the row's places first")
        #expect(focus([a, b], selection: ["b"]).focus.map(\.id) == ["b"], "then the pins that were clicked")
        let missing = focus([b], highlighted: [a.location])
        #expect(missing.highlightedMarkers.count == 0)
        #expect(!missing.hasFocus, "a row whose places are not on the map leaves every place in focus")
    }

    @Test("the keys change with the selection and with the places")
    func keysChangeWithTheSelectionAndWithThePlaces() {
        let a = place("a")
        let b = place("b")
        #expect(focus([a, b]).focusKey == "")
        #expect(focus([a, b]).placesKey == "a,b")
        #expect(focus([b, a], selection: ["a", "b"]).focusKey == "a,b", "sorted, so the order of arrival does not matter")
        #expect(focus([b, a], selection: ["a", "b"], closeUp: true).focusKey == "a,b|close")
        #expect(focus([a, b], selection: ["a"]).placesKey == "", "with a selection the camera follows the selection, not the places")
    }
}
