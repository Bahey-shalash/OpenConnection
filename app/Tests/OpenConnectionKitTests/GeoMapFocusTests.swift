import PolicyWire
import XCTest
@testable import OpenConnectionKit

/// Which places of the map get thick arcs, thin arcs and pills, what changes the camera, and the words on a pin.
final class GeoMapFocusTests: XCTestCase {
    private func place(_ id: String, bytes: UInt64 = 1, active: Int = 0, connections: Int = 1, denied: Int = 0, city: String? = nil) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", city: city ?? id, latitude: 1, longitude: 2), title: "Title \(id)",
            connections: connections, active: active, allowed: connections - denied, denied: denied, bytesIn: bytes, bytesOut: 0,
            lastSeen: Date(timeIntervalSince1970: 0))
    }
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

    func testWithNoSelectionTheThreeBusiestPlacesWithAConnectionOpenGetThickArcsAndTheEightBusiestPills() {
        let f = focus(many)
        XCTAssertFalse(f.hasFocus)
        XCTAssertEqual(f.focus.count, 200, "every place is in focus")
        XCTAssertEqual(f.strongTargets.map(\.id), ["p0", "p1", "p2"], "only places with a connection open now, three at most")
        XCTAssertEqual(f.labelled, Set((0..<8).map { "p\($0)" }))
        XCTAssertEqual([GeoMapFocus.idleArcLimit, GeoMapFocus.idlePillLimit], [3, 8])
    }
    func testThinArcsGoToTheFirstHundredAndFiftyPlacesExceptTheThickOnes() {
        let f = focus(many)
        XCTAssertEqual(f.thinTargets.count, 147, "150 places, three of them thick")
        XCTAssertFalse(f.thinTargets.contains { $0.id == "p0" })
        XCTAssertTrue(f.thinTargets.contains { $0.id == "p3" })
        XCTAssertFalse(f.thinTargets.contains { $0.id == "p150" }, "the 151st place gets no thin arc")
    }
    func testASelectionIsFramedWithUpToFortyThickArcsAndTwelvePills() {
        let f = focus(many, selection: Set(many.prefix(50).map(\.id)))
        XCTAssertTrue(f.hasFocus)
        XCTAssertEqual(f.focus.count, 50)
        XCTAssertEqual(f.strongTargets.count, 40)
        XCTAssertEqual(f.labelled.count, 12)
        XCTAssertEqual(f.thinTargets.count, 150 - 40, "the thick ones among the first 150 are left out of the thin ones")
    }
    func testASelectedRowOutranksClickedPinsAndFlyingToItNeedsItsPlacesOnTheMap() {
        let a = place("a")
        let b = place("b")
        let row = focus([a, b], highlighted: [a.location], selection: ["b"])
        XCTAssertEqual(row.focus.map(\.id), ["a"], "the row's places first")
        XCTAssertEqual(focus([a, b], selection: ["b"]).focus.map(\.id), ["b"], "then the pins that were clicked")
        let missing = focus([b], highlighted: [a.location])
        XCTAssertEqual(missing.highlightedMarkers.count, 0)
        XCTAssertFalse(missing.hasFocus, "a row whose places are not on the map leaves every place in focus")
    }
    func testTheKeysChangeWithTheSelectionAndWithThePlaces() {
        let a = place("a")
        let b = place("b")
        XCTAssertEqual(focus([a, b]).focusKey, "")
        XCTAssertEqual(focus([a, b]).placesKey, "a,b")
        XCTAssertEqual(focus([b, a], selection: ["a", "b"]).focusKey, "a,b", "sorted, so the order of arrival does not matter")
        XCTAssertEqual(focus([b, a], selection: ["a", "b"], closeUp: true).focusKey, "a,b|close")
        XCTAssertEqual(focus([a, b], selection: ["a"]).placesKey, "", "with a selection the camera follows the selection, not the places")
    }

    func testTheWordsOnAPin() throws {
        try useShippedCatalogue()
        let one = place("Berlin", connections: 1)
        let many = place("Paris", connections: 3, denied: 2)
        XCTAssertEqual(GeoPlaceText.connections(one), "1 connection")
        XCTAssertEqual(GeoPlaceText.connections(many), "3 connections")
        XCTAssertEqual(GeoPlaceText.help(many, bytes: "1.2 MB"), "Title Paris: 3 connections, 1.2 MB")
        XCTAssertEqual(GeoPlaceText.accessibilityLabel(one, bytes: "5 KB"), "Title Berlin, 1 connection, 5 KB")
        XCTAssertEqual(GeoPlaceText.rowDetail(one), "1 connection")
        XCTAssertEqual(GeoPlaceText.rowDetail(many), "3 connections, 2 denied")
        XCTAssertEqual(GeoPlaceText.pillCaption(many), "Paris")
        var noCity = place("x")
        noCity.location = TrafficLocation(kind: .located, countryCode: "XX", latitude: 1, longitude: 2)
        XCTAssertEqual(GeoPlaceText.pillCaption(noCity), "Title x", "the title when the place has no city")
    }
}
