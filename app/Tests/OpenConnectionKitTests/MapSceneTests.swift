import Foundation
import MapKit
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What reaches the map. MapKit makes every line and pin again for each update, so numbers that change nothing one can see must not.
struct MapSceneTests {
    private func place(_ id: String, bytes: UInt64, connections: Int = 3, denied: Int = 0, active: Int = 0) -> GeoMarker {
        GeoMapFakes.place(id, bytes: bytes, active: active, connections: connections, denied: denied)
    }
    private func pins(_ places: [GeoMarker]) -> [MapScene.Pin] {
        let maximum = places.map(\.bytes).max() ?? 0
        return places.compactMap { MapScene.Pin($0, radius: MapScene.radius($0, maximum: maximum), isChosen: false, isFaded: false, name: nil) }
    }
    private func arcs(_ places: [GeoMarker]) -> [MapScene.Arc] {
        MapScene.arcs(GeoMapFocus(placed: places, highlighted: [], selection: [], closeUp: false))
    }

    @Test("a few more bytes and connections draw nothing new")
    func fewMoreBytesDrawNothingNew() {
        let before = [place("a", bytes: 1_000_000), place("b", bytes: 400_000)]
        let after = [place("a", bytes: 1_000_900, connections: 4), place("b", bytes: 400_100, connections: 5)]
        #expect(before != after)
        #expect(pins(before) == pins(after))
        #expect(arcs(before) == arcs(after))
    }

    @Test("two places that change ranks keep their thin lines")
    func placesThatChangeRanksKeepTheirLines() {
        #expect(arcs([place("a", bytes: 9), place("b", bytes: 8)]) == arcs([place("b", bytes: 10), place("a", bytes: 9)]))
    }

    @Test("what can be seen does reach the map")
    func whatCanBeSeenReachesTheMap() {
        let before = [place("a", bytes: 1_000), place("b", bytes: 10)]
        #expect(pins(before) != pins([place("a", bytes: 1_000), place("b", bytes: 900)]), "a pin grew")
        #expect(pins(before) != pins([place("a", bytes: 1_000), place("b", bytes: 10, denied: 1)]), "its ring turned orange")
        #expect(arcs(before) != arcs([place("a", bytes: 1_000, active: 1), place("b", bytes: 10)]), "a connection opened, so its line is thick")
        #expect(arcs(before) != arcs(before + [place("c", bytes: 1)]))
        let mixed = arcs([place("a", bytes: 1, denied: 1, active: 1)]).first
        #expect(mixed?.isMixed == true && mixed?.isDenied == false)
        #expect(arcs([place("a", bytes: 1, denied: 3, active: 1)]).first?.isDenied == true)
    }

    @Test("the size of a pin moves in half points")
    func sizeMovesInHalfPoints() {
        #expect(MapScene.radius(place("a", bytes: 100), maximum: 100) == 14)
        #expect(MapScene.radius(place("a", bytes: 0), maximum: 100) == 7)
        for bytes in stride(from: UInt64(1), through: 100, by: 7) {
            let r = MapScene.radius(place("a", bytes: bytes), maximum: 100)
            #expect(r * 2 == (r * 2).rounded())
            #expect(abs(r - GeoMapModel.radius(bytes: bytes, maximum: 100, smallest: 7, largest: 14)) <= 0.25)
        }
    }

    /// "Unknown Location" lay under Apple's logo when this Mac was in the lower half of the map.
    @Test("the last hanging pill ends above Apple's logo, and the pills do not touch", arguments: [0.1, 0.3, 0.5, 0.6, 0.7, 0.8, 0.95], [1, 2, 3])
    func lastHangingPillEndsAboveTheLogo(share: Double, count: Int) {
        let height = 480.0
        let rect = MKMapRect(x: 0, y: 1_000, width: 9_000, height: 4_800)
        let y = rect.minY + rect.height * share
        let dock = PillDock(at: y, in: rect, count: count, height: height)
        let step = dock.step / rect.height * height
        #expect(step >= 34 - 0.001)
        let last = share * height + (dock.isBelow ? 1 : -1) * step * Double(count)
        if dock.isBelow { #expect(last + 28 <= height - 30 + 0.001) } else { #expect(last - 28 >= 0) }
        #expect(dock.isBelow == (share < 0.65), "they go where there is room")
    }
}
