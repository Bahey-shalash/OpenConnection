import Foundation
import MapKit
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// Which places the map's camera frames.
@MainActor struct GeoMapViewTests {
    private func marker(_ id: String, bytes: UInt64, connections: Int = 1, lat: Double = 46.5) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", latitude: lat, longitude: 6.6), title: id, connections: connections, active: 0,
            allowed: connections, denied: 0, bytesIn: bytes, bytesOut: 0, lastSeen: Date(timeIntervalSince1970: 0))
    }

    /// Pins invariants.md U09: the camera frames the busiest places holding nine tenths of the bytes, at most eight.
    @Test("the camera frames the busiest places holding nine tenths of the bytes, at most eight")
    func cameraFramesTheBusiestPlacesHoldingNineTenthsOfTheBytesAtMostEight() {
        let dominant = [marker("big", bytes: 1_000), marker("a", bytes: 50), marker("b", bytes: 50)]
        #expect(GeoMapView.framed(dominant, selection: false).map(\.id) == ["big"], "100 of 110 bytes reach nine tenths at once")
        let even = (0..<12).map { marker("p\($0)", bytes: 100) }
        #expect(GeoMapView.framed(even, selection: false).count == 8, "never more than eight")
        let spread = [marker("x", bytes: 60), marker("y", bytes: 30), marker("z", bytes: 10)]
        #expect(GeoMapView.framed(spread, selection: false).map(\.id) == ["x", "y"], "60 and 30 reach exactly 90 of 100")
        #expect(GeoMapView.framed(Array(even.prefix(2)), selection: false).count == 2, "two places or fewer are all framed")
    }

    /// Pins invariants.md U09: with no bytes at all the five places with most connections set the frame.
    @Test("without bytes the five busiest by connections set the frame")
    func withoutBytesTheFiveBusiestByConnectionsSetTheFrame() {
        let places = (0..<7).map { marker("q\($0)", bytes: 0, connections: $0 + 1) }
        #expect(GeoMapView.framed(places, selection: false).map(\.id) == ["q6", "q5", "q4", "q3", "q2"])
        #expect(GeoMapView.framed(places, selection: true).count == 7, "a selection is framed whole")
    }

    private func placed(_ id: String, lat: Double, lon: Double, bytes: UInt64, connections: Int = 1) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", latitude: lat, longitude: lon), title: id, connections: connections,
            active: 0, allowed: connections, denied: 0, bytesIn: bytes, bytesOut: 0, lastSeen: Date(timeIntervalSince1970: 0))
    }

    @Test("without a selection the busiest places set the frame and far-away places keep their arcs only")
    func withoutASelectionTheBusiestPlacesSetTheFrame() {
        let places = [
            placed("renens", lat: 46.5, lon: 6.6, bytes: 6_000_000), placed("frankfurt", lat: 50.1, lon: 8.7, bytes: 1_500_000),
            placed("cupertino", lat: 37.3, lon: -122.0, bytes: 40_000), placed("toronto", lat: 43.7, lon: -79.4, bytes: 0)
        ]
        #expect(GeoMapView.framed(places, selection: false).map(\.id) == ["renens", "frankfurt"])
        #expect(GeoMapView.framed(places, selection: true).count == 4, "a selection is framed whole")
        let unplaced = GeoMarker(
            id: "local", location: .local, title: "Local Network", connections: 9, active: 0, allowed: 9, denied: 0, bytesIn: 9, bytesOut: 0, lastSeen: Date())
        #expect(!GeoMapView.framed(places + [unplaced], selection: true).contains { $0.id == "local" })
    }

    /// A selected row flies the camera to its servers: one place gets a city-sized frame, not the continent minimum.
    @Test("a selected place is framed at city scale")
    func selectedPlaceIsFramedAtCityScale() {
        let lausanne = CLLocationCoordinate2D(latitude: 46.52, longitude: 6.63)
        let perMeter = MKMapPointsPerMeterAtLatitude(lausanne.latitude)
        let close = GeoMapView.rect(fitting: [lausanne], minimum: 5_000 * perMeter)
        #expect(close.width / perMeter < 10_000, "a street-scale frame is a few kilometres wide")
        #expect(close.contains(MKMapPoint(lausanne)))
        #expect(GeoMapView.rect(fitting: [lausanne, CLLocationCoordinate2D(latitude: 47.37, longitude: 8.54)]).width > close.width * 100)
    }

    /// The inspector floats over the right of the map: the frame keeps the places in the uncovered part.
    @Test("the frame leaves room for the floating inspector")
    func frameLeavesRoomForTheFloatingInspector() {
        let places = MKMapRect(x: 1_000_000, y: 2_000_000, width: 400_000, height: 300_000)
        let size = CGSize(width: 1000, height: 600)
        let camera = GeoMapView.rect(places, in: size, trailingInset: 350)
        #expect(
            abs(camera.width / camera.height - 1000.0 / 600.0) <= 0.001, "the camera rect has the view's shape, so MapKit adds no margin of its own")
        let openRight = camera.minX + camera.width * 650 / 1000
        #expect(places.maxX <= openRight + 1, "the places end before the inspector starts")
        #expect(places.minX >= camera.minX)
        #expect(places.minY >= camera.minY)
        #expect(places.maxY <= camera.maxY + 1)
        #expect(MKMapRectEqualToRect(GeoMapView.rect(places, in: size, trailingInset: 0), places), "without the inspector nothing changes")
    }

    /// MapKit does not zoom out far enough to show the whole world on a narrow map: the frame used to end up between the places.
    @Test("a narrow map frames the places that fit, the first ones first")
    func narrowMapFramesThePlacesThatFit() {
        let (cairo, frankfurt, ashburn) = (
            CLLocationCoordinate2D(latitude: 30, longitude: 31.2), CLLocationCoordinate2D(latitude: 50.1, longitude: 8.7),
            CLLocationCoordinate2D(latitude: 39, longitude: -77.5)
        )
        let all = [cairo, frankfurt, ashburn]
        #expect(GeoMapView.together(all, in: CGSize(width: 1000, height: 600), trailingInset: 0).count == 3)
        let size = CGSize(width: 560, height: 800)
        let kept = GeoMapView.together(all, in: size, trailingInset: 346)
        #expect(kept.map(\.longitude) == [31.2, 8.7], "Ashburn does not fit beside the inspector")
        #expect(GeoMapView.together([ashburn], in: size, trailingInset: 346).count == 1, "one place always fits")
        let camera = GeoMapView.rect(GeoMapView.rect(fitting: kept), in: size, trailingInset: 346)
        #expect(camera.width <= MKMapRect.world.width * 560 / 1500 + 1, "no wider than MapKit can show")
        let openRight = camera.minX + camera.width * (560 - 346) / 560
        for place in kept.map(MKMapPoint.init) {
            #expect(place.x > camera.minX && place.x < openRight, "the place is in the uncovered part")
        }
    }

    @Test("places on both sides of the date line are framed across it")
    func placesOnBothSidesOfTheDateLineAreFramedAcrossIt() {
        let (auckland, sanFrancisco) = (CLLocationCoordinate2D(latitude: -36.8, longitude: 174.8), CLLocationCoordinate2D(latitude: 37.8, longitude: -122.4))
        let world = MKMapRect.world.width
        let size = CGSize(width: 900, height: 800)
        for places in [[auckland, sanFrancisco], [sanFrancisco, auckland]] {
            #expect(GeoMapView.together(places, in: size, trailingInset: 346).count == 2, "they are a sixth of the world apart")
            let rect = GeoMapView.rect(fitting: places)
            #expect(rect.width < world / 2, "the short way, over the Pacific")
            for place in places.map(MKMapPoint.init) {
                #expect([-world, 0, world].contains { rect.minX < place.x + $0 && place.x + $0 < rect.maxX })
            }
        }
        // The pills hang from a point that the rect may show a world away.
        let rect = MKMapRect(x: world - 640, y: 0, width: 1_000, height: 600)
        let near = GeoMapView.withRoom(rect, beside: MKMapPoint(x: 0, y: 300), in: CGSize(width: 1_000, height: 600), trailingInset: 346)
        #expect(near.width > rect.width, "the point is under the inspector")
    }

    /// The monitor for scrolls of the whole app was put in with the first map and never taken out.
    /// Pins invariants.md U22: Home's pins are laid over the map, so they have to find their places themselves.
    @Test("a place is found on the part of the world the map shows, also past the date line")
    func placeIsFoundOnThePartOfTheWorldTheMapShowsAlsoPastTheDateLine() throws {
        let world = MKMapRect.world
        let size = CGSize(width: 800, height: 400)
        let centre = MKMapPoint(x: world.midX, y: world.midY).coordinate
        let whole = try #require(StillPins.projection(of: world, on: size))
        #expect(abs(whole(centre).x - 400) < 0.01 && abs(whole(centre).y - 200) < 0.01)
        // The map shows the end of the world on its left half and the beginning on its right half.
        let across = MKMapRect(x: world.width * 0.75, y: 0, width: world.width / 2, height: world.height)
        let point = try #require(StillPins.projection(of: across, on: size))
        #expect(abs(point(MKMapPoint(x: world.width * 0.125, y: world.midY).coordinate).x - 600) < 0.01)
        #expect(StillPins.projection(of: .null, on: size) == nil)
    }

    @Test("scrolls are listened to only while a map is on screen")
    func scrollsAreListenedToOnlyWhileAMapIsOnScreen() {
        let zoom = MapScrollZoom()
        let (page, window) = (LiveCamera(), LiveCamera())
        #expect(zoom.monitor == nil)
        zoom.start(page)
        zoom.start(window)
        zoom.stop(page)
        #expect(zoom.monitor != nil, "one map is still there")
        zoom.stop(page)
        #expect(zoom.monitor != nil, "one stop too many does not count against another map")
        zoom.stop(window)
        #expect(zoom.monitor == nil)
        zoom.start(page)
        #expect(zoom.monitor != nil)
        zoom.stop(page)
    }

    @Test("the pills under this Mac stay beside the inspector and the zoom buttons")
    func pillsUnderThisMacStayBesideTheInspector() {
        let size = CGSize(width: 1_000, height: 600)
        let rect = MKMapRect(x: 0, y: 0, width: 1_000, height: 600)
        func x(_ point: Double, in r: MKMapRect) -> Double { (point - r.minX) / r.width * 1_000 }
        let near = GeoMapView.withRoom(rect, beside: MKMapPoint(x: 640, y: 300), in: size, trailingInset: 346)
        #expect(x(640, in: near) <= 1_000 - 346 - 99 && near.minX == 0 && near.midY == rect.midY)
        let far = GeoMapView.withRoom(rect, beside: MKMapPoint(x: 300, y: 300), in: size, trailingInset: 346)
        #expect(far.width == rect.width, "with room nothing changes")
        let edge = GeoMapView.withRoom(rect, beside: MKMapPoint(x: 990, y: 300), in: size, trailingInset: 0)
        #expect(x(990, in: edge) <= 1_000 - 145, "at the edge of the window too, beside the zoom buttons")
        let low = GeoMapView.withRoom(MKMapRect(x: 400, y: 0, width: 200, height: 600), beside: MKMapPoint(x: 590, y: 300), in: size, trailingInset: 0)
        #expect(low.width == 1_000 && low.minX == 0, "MapKit shows more than a narrow rect, so there is room")
    }

    @Test("a blocked and a mixed place differ from an allowed one and from each other without colour")
    func verdictsDifferWithoutColour() {
        #expect(PinVerdict(denied: 2, allowed: 0, onlyDenied: true) == .blocked)
        #expect(PinVerdict(denied: 1, allowed: 1, onlyDenied: false) == .mixed)
        #expect(PinVerdict(denied: 0, allowed: 3, onlyDenied: false) == .allowed)
        #expect(PinVerdict.allCases.map(\.symbol) == [nil, "minus", "xmark"])
        #expect(Set(PinVerdict.allCases.map(\.arcDash)).count == PinVerdict.allCases.count)
    }
}
