import XCTest
import MapKit
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// The map frames where the traffic is; far-away places keep their arcs but do not set the camera.
final class MapFramingTests: XCTestCase {
    private func marker(_ id: String, lat: Double, lon: Double, bytes: UInt64, connections: Int = 1) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", latitude: lat, longitude: lon), title: id, connections: connections,
            active: 0, allowed: connections, denied: 0, bytesIn: bytes, bytesOut: 0, lastSeen: Date(timeIntervalSince1970: 0))
    }
    func testWithoutASelectionTheBusiestPlacesSetTheFrame() {
        let places = [
            marker("renens", lat: 46.5, lon: 6.6, bytes: 6_000_000), marker("frankfurt", lat: 50.1, lon: 8.7, bytes: 1_500_000),
            marker("cupertino", lat: 37.3, lon: -122.0, bytes: 40_000), marker("toronto", lat: 43.7, lon: -79.4, bytes: 0)
        ]
        XCTAssertEqual(GeoMapView.framed(places, selection: false).map(\.id), ["renens", "frankfurt"])
        XCTAssertEqual(GeoMapView.framed(places, selection: true).count, 4, "a selection is framed whole")
        let unplaced = GeoMarker(
            id: "local", location: .local, title: "Local Network", connections: 9, active: 0, allowed: 9, denied: 0, bytesIn: 9, bytesOut: 0, lastSeen: Date())
        XCTAssertFalse(GeoMapView.framed(places + [unplaced], selection: true).contains { $0.id == "local" })
    }

    /// A selected row flies the camera to its servers: one place gets a city-sized frame, not the continent minimum.
    func testASelectedPlaceIsFramedAtCityScale() {
        let lausanne = CLLocationCoordinate2D(latitude: 46.52, longitude: 6.63)
        let perMeter = MKMapPointsPerMeterAtLatitude(lausanne.latitude)
        let close = GeoMapView.rect(fitting: [lausanne], minimum: 5_000 * perMeter)
        XCTAssertLessThan(close.width / perMeter, 10_000, "a street-scale frame is a few kilometres wide")
        XCTAssertTrue(close.contains(MKMapPoint(lausanne)))
        XCTAssertGreaterThan(GeoMapView.rect(fitting: [lausanne, CLLocationCoordinate2D(latitude: 47.37, longitude: 8.54)]).width, close.width * 100)
    }
    /// The inspector floats over the right of the map: the frame keeps the places in the uncovered part.
    func testTheFrameLeavesRoomForTheFloatingInspector() {
        let places = MKMapRect(x: 1_000_000, y: 2_000_000, width: 400_000, height: 300_000)
        let size = CGSize(width: 1000, height: 600)
        let camera = GeoMapView.rect(places, in: size, trailingInset: 350)
        XCTAssertEqual(
            camera.width / camera.height, 1000.0 / 600.0, accuracy: 0.001, "the camera rect has the view's shape, so MapKit adds no margin of its own")
        let openRight = camera.minX + camera.width * 650 / 1000
        XCTAssertLessThanOrEqual(places.maxX, openRight + 1, "the places end before the inspector starts")
        XCTAssertGreaterThanOrEqual(places.minX, camera.minX)
        XCTAssertGreaterThanOrEqual(places.minY, camera.minY)
        XCTAssertLessThanOrEqual(places.maxY, camera.maxY + 1)
        XCTAssertTrue(MKMapRectEqualToRect(GeoMapView.rect(places, in: size, trailingInset: 0), places), "without the inspector nothing changes")
    }
    func testCodeSignatureOfASystemProgramIsApple() {
        let ls = CodeSignatureInfo.read(path: "/bin/ls")
        XCTAssertEqual(ls?.identifier, "com.apple.ls")
        XCTAssertEqual(ls?.signerDescription, "Apple (part of macOS)")
        XCTAssertNil(CodeSignatureInfo.read(path: "/no/such/program"))
    }
}
