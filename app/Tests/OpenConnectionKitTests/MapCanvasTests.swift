import MapKit
import PolicyWire
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The map view under the pins: what MapKit is given to draw, and what counts as a hand on the map.
@MainActor struct MapCanvasTests {
    private let size = CGSize(width: 800, height: 600)
    private let me = MyLocation(latitude: 47, longitude: 8, city: "Here")
    private let europe = MKMapRect(x: 120_000_000, y: 70_000_000, width: 40_000_000, height: 30_000_000)

    private func place(_ id: String, _ latitude: Double, _ longitude: Double, denied: Int = 0, allowed: Int = 1) -> GeoMarker {
        var place = GeoMapFakes.place(id, city: id)
        (place.location.latitude, place.location.longitude) = (latitude, longitude)
        (place.denied, place.allowed) = (denied, allowed)
        return place
    }
    private func scene(thin: [GeoMarker] = [], strong: [GeoMarker] = [], radius: CGFloat = 10, pills: [MapScene.Pill] = []) -> MapScene {
        MapScene(
            me: me, arcs: thin.compactMap { MapScene.Arc(to: $0, isStrong: false) } + strong.compactMap { MapScene.Arc(to: $0, isStrong: true) },
            pins: (thin + strong).compactMap { MapScene.Pin($0, radius: radius, isChosen: false, isFaded: false, name: nil) }, pills: pills,
            pillsHangBelow: true, isSatellite: false, showsRelief: false, trailingInset: 0, bits: false)
    }
    private func pill(_ id: String, isChosen: Bool = false) -> MapScene.Pill {
        MapScene.Pill(
            id: id, title: id, symbol: nil, isChosen: isChosen, isDenied: false, coordinate: MyLocation(latitude: id == "a" ? 40 : 30, longitude: 8, city: ""))
    }
    /// What the page around the map hears.
    @MainActor private final class Heard {
        var taken = 0, rested: [MKMapRect] = []
    }
    /// A map view with its driver.
    @MainActor private struct Page {
        let holder: MapHolder, driver: MapDriver, camera: LiveCamera, heard: Heard
        init(_ scene: MapScene, lastShown: MKMapRect? = nil, size: CGSize) {
            (camera, heard) = (LiveCamera(), Heard())
            let canvas = Self.canvas(scene, .automatic, lastShown, size, camera, heard)
            (holder, driver) = (MapHolder(size: size), MapDriver(canvas))
            driver.takeOver(holder)
            driver.update(to: canvas, flying: false)
        }
        func show(_ scene: MapScene, position: MapCameraPosition = .automatic, size: CGSize) {
            driver.update(to: Self.canvas(scene, position, nil, size, camera, heard), flying: false)
        }
        var overlays: [DrawnLine] { holder.map.overlays(in: .aboveRoads).compactMap { $0 as? DrawnLine } }
        private static func canvas(
            _ scene: MapScene, _ position: MapCameraPosition, _ lastShown: MKMapRect?, _ size: CGSize, _ camera: LiveCamera, _ heard: Heard
        ) -> MapCanvas {
            MapCanvas(
                scene: scene, isInteractive: false, position: position, lastShown: lastShown, size: size, camera: camera, taken: { heard.taken += 1 },
                rested: { rect, _ in heard.rested.append(rect) })
        }
    }

    @Test("the lines lie in their order: circles, thin arcs, thick ones on their shade, the lines of the pills")
    func orderOfTheLines() {
        let lines = MapLine.all(
            of: scene(
                thin: [place("a", 50, 10)],
                strong: [place("b", 52, 13), place("c", 48, 2, denied: 1), place("d", 40, 2, denied: 1, allowed: 0)], pills: [pill("a"), pill("b")]))
        #expect(lines.dropFirst(5).map(\.look) == [.thin, .shade, .allowed, .shade, .mixed, .shade, .blocked, .hanging, .hanging])
        #expect(lines.prefix(5).allSatisfy { $0.look == .circle })
        let chosen = MapLine.all(of: scene(pills: [pill("a"), pill("b", isChosen: true)]))
        #expect(chosen.dropFirst(5).map(\.look) == [.chosen], "a selected pill keeps its line alone")
    }

    @Test("a denial is dashed as well as red, and an allowed line is whole")
    func strokesOfTheLines() throws {
        let page = Page(scene(strong: [place("b", 52, 13), place("d", 40, 2, denied: 1, allowed: 0)]), size: size)
        let allowed = try #require(page.overlays.first { $0.look == .allowed }).renderer
        #expect(allowed.lineWidth == 3 && allowed.lineDashPattern == nil)
        let blocked = try #require(page.overlays.first { $0.look == .blocked }).renderer
        #expect(blocked.lineDashPattern == PinVerdict.blocked.arcDash.map { NSNumber(value: Double($0)) })
    }

    @Test("an arc over the edge of the world is drawn in two parts, above what lies below it")
    func arcOverTheEdge() {
        let page = Page(scene(thin: [place("near", 50, 10)]), size: size)
        page.show(scene(thin: [place("far", 21, -158), place("near", 50, 10)]), size: size)
        #expect(MapLine(look: .thin, from: MapSpot(latitude: 35, longitude: 140), to: MapSpot(latitude: 37, longitude: -122)).parts.count == 2)
        #expect(page.overlays.prefix(5).allSatisfy { $0.look == .circle })
        #expect(page.overlays.dropFirst(5).allSatisfy { $0.look == .thin })
    }

    @Test("a pin that only changed is no work for MapKit")
    func changedPinTouchesNothing() {
        let page = Page(scene(thin: [place("a", 50, 10)]), size: size)
        let (lines, markers) = (page.overlays, page.holder.map.annotations.map(ObjectIdentifier.init))
        page.show(scene(thin: [place("a", 50, 10)], radius: 12), size: size)
        #expect(page.overlays.elementsEqual(lines) { $0 === $1 })
        #expect(Set(page.holder.map.annotations.map(ObjectIdentifier.init)) == Set(markers))
    }

    @Test("only the lines and markers of the places that changed are exchanged")
    func onlyChangesReachMapKit() {
        let (a, b, c) = (place("a", 50, 10), place("b", 52, 13), place("c", 48, 2))
        let page = Page(scene(thin: [a, b], strong: [c]), size: size)
        let before = page.overlays
        #expect(before.count == 5 + 2 + 2)
        #expect(page.holder.map.annotations.count == 4, "three pins and My Location")
        page.show(scene(thin: [b], strong: [a, c]), size: size)
        let after = page.overlays
        #expect(after.map(\.look).suffix(5) == [.thin, .shade, .allowed, .shade, .allowed])
        #expect(after.filter { line in before.contains { $0 === line } }.count == 8, "all but the thin line to a")
        page.show(scene(thin: [b]), size: size)
        #expect(page.overlays.count == 6 && page.holder.map.annotations.count == 2)
    }

    @Test("the marker under a pin is not seen, not clicked and always there")
    func hiddenMarkers() throws {
        let page = Page(scene(thin: [place("a", 50, 10)]), size: size)
        let map = page.holder.map
        let place = try #require(map.annotations.first)
        let marker = try #require(page.driver.mapView(map, viewFor: place))
        #expect(marker is MKMarkerAnnotationView, "Apple's names give way to no other kind")
        #expect(marker.alphaValue == 0 && !marker.isEnabled && marker.displayPriority == .required)
        #expect(marker.hitTest(marker.frame.origin) == nil)
    }

    @Test("the camera goes where it is sent, which is no hand on the map")
    func ownMoves() async throws {
        let page = Page(scene(), size: size)
        page.show(scene(), position: .rect(europe), size: size)
        await Task.yield()
        #expect(page.holder.map.visibleMapRect.contains(europe.insetBy(dx: 1000, dy: 1000)))
        #expect(page.heard.taken == 0)
        #expect(page.heard.rested.count == 1, "told once, however often MapKit spoke")
        #expect(MKMapRectEqualToRect(page.camera.rect, page.holder.map.visibleMapRect))
    }

    @Test("a new map view, after the plot say, shows what the one before showed last")
    func newViewKeepsThePlace() async {
        let page = Page(scene(), lastShown: europe, size: size)
        #expect(page.holder.map.visibleMapRect.contains(europe.insetBy(dx: 1000, dy: 1000)))
        #expect(page.holder.map.visibleMapRect.width < europe.width * 1.5)
        await Task.yield()
        #expect(page.heard.taken == 0)
        #expect(page.heard.rested.allSatisfy { $0.contains(europe.insetBy(dx: 1000, dy: 1000)) }, "the default place is never told")
    }

    @Test("a new size is no hand on the map, and the camera waits for it")
    func newSize() async {
        let page = Page(scene(), size: size)
        page.show(scene(), position: .rect(europe), size: CGSize(width: 400, height: 300))
        #expect(!page.holder.map.visibleMapRect.contains(europe), "the map has its old size still")
        page.holder.setFrameSize(CGSize(width: 400, height: 300))
        await Task.yield()
        #expect(page.holder.map.bounds.size == CGSize(width: 400, height: 300))
        #expect(abs(page.holder.map.visibleMapRect.width / europe.width - 1) < 0.01)
        #expect(page.camera.size == CGSize(width: 400, height: 300))
        #expect(page.heard.taken == 0)
    }

    @Test("a move that nobody asked for is a hand on the map")
    func handOnTheMap() {
        let page = Page(scene(), size: size)
        page.holder.map.setVisibleMapRect(europe, animated: false)
        #expect(page.heard.taken > 0)
    }
}
