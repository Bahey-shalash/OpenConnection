import PortsTestSupport
import XCTest
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// What the map's pills and camera are built from, as far as the model decides it: the framed places, the places without
/// coordinates, the Private Relay pill and My Location.
@MainActor final class GeoMapPillsModelTests: XCTestCase {
    private func marker(_ id: String, bytes: UInt64, connections: Int = 1, lat: Double = 46.5) -> GeoMarker {
        GeoMarker(
            id: id, location: TrafficLocation(kind: .located, countryCode: "XX", latitude: lat, longitude: 6.6), title: id, connections: connections, active: 0,
            allowed: connections, denied: 0, bytesIn: bytes, bytesOut: 0, lastSeen: Date(timeIntervalSince1970: 0))
    }

    /// Pins invariants.md U09: the camera frames the busiest places holding nine tenths of the bytes, at most eight.
    func testTheCameraFramesTheBusiestPlacesHoldingNineTenthsOfTheBytesAtMostEight() {
        let dominant = [marker("big", bytes: 1_000), marker("a", bytes: 50), marker("b", bytes: 50)]
        XCTAssertEqual(GeoMapView.framed(dominant, selection: false).map(\.id), ["big"], "100 of 110 bytes reach nine tenths at once")
        let even = (0..<12).map { marker("p\($0)", bytes: 100) }
        XCTAssertEqual(GeoMapView.framed(even, selection: false).count, 8, "never more than eight")
        let spread = [marker("x", bytes: 60), marker("y", bytes: 30), marker("z", bytes: 10)]
        XCTAssertEqual(GeoMapView.framed(spread, selection: false).map(\.id), ["x", "y"], "60 and 30 reach exactly 90 of 100")
        XCTAssertEqual(GeoMapView.framed(Array(even.prefix(2)), selection: false).count, 2, "two places or fewer are all framed")
    }

    /// Pins invariants.md U09: with no bytes at all the five places with most connections set the frame.
    func testWithoutBytesTheFiveBusiestByConnectionsSetTheFrame() {
        let places = (0..<7).map { marker("q\($0)", bytes: 0, connections: $0 + 1) }
        XCTAssertEqual(GeoMapView.framed(places, selection: false).map(\.id), ["q6", "q5", "q4", "q3", "q2"])
        XCTAssertEqual(GeoMapView.framed(places, selection: true).count, 7, "a selection is framed whole")
    }

    /// Pins invariants.md U04 and U05: the places are ordered by bytes (the first eight carry city pills) and a place without
    /// coordinates is a pill of its own that selects like a pin.
    func testPlacesWithoutCoordinatesAreSelectablePillsAndTheFirstEightPlacedAreTheBusiest() async throws {
        let source = FakeTraffic()
        var groups: [[String: Any]] = []
        for i in 0..<10 {
            groups.append(
                GeoMapTests.group(
                    "P\(i)", country: "DE", city: "City\(i)", lat: 50 + Double(i), lon: 8, connections: 1, bytesIn: UInt64(100 + i * 10)))
        }
        groups.append(GeoMapTests.group("local", kind: "localNetwork", connections: 4, bytesIn: 5))
        source.geo = try GeoMapTests.summary(groups)
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertEqual(geo.placed.prefix(8).map(\.id), (0..<8).map { "P\(9 - $0)" }, "the busiest eight come first")
        XCTAssertEqual(geo.unplaced.map(\.id), ["local"])
        geo.toggle("local")
        XCTAssertEqual(geo.selectedLocations, [TrafficLocation.local])
        geo.toggle("P9", extend: true)
        XCTAssertEqual(geo.selection, ["local", "P9"], "Command-click extends the selection")
        geo.toggle("P1")
        XCTAssertEqual(geo.selection, ["P1"], "a plain click replaces it")
    }

    /// Pins invariants.md U05: the Private Relay pill counts only ingress hosts, exists only while some are counted, and its filter
    /// lists only them.
    func testThePrivateRelayPillIsCountedFromIngressHostsAndFiltersTheList() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = Int64(now.timeIntervalSince1970)
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row("relay", process: "/bin/a", host: "mask.icloud.com", domain: "icloud.com", lastSeen: t - 10),
            try FakeTraffic.row("plain", process: "/bin/a", host: "www.example.com", domain: "example.com", lastSeen: t - 10)
        ]
        let model = MonitorScreenModel()
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        XCTAssertEqual(model.privateRelayCount, 0, "no pill before anything is counted")
        await model.refresh()
        XCTAssertEqual(model.privateRelayCount, 1)
        XCTAssertEqual(model.records.count, 2)
        model.onlyPrivateRelay = true
        XCTAssertEqual(model.records.map(\.id), ["relay"])
        model.onlyPrivateRelay.toggle()
        XCTAssertEqual(model.records.count, 2)
    }

    /// Pins invariants.md U13: a place set by hand is used only when its latitude and longitude are in range.
    func testAnInvalidPlaceSetByHandIsIgnored() {
        let provider = MyLocationProvider()
        provider.manual = { AppSettings.ManualLocation(latitude: 95, longitude: 10, name: "Nowhere") }
        provider.refresh()
        XCTAssertEqual(provider.fix.source, .timeZone)
        provider.manual = { AppSettings.ManualLocation(latitude: 10, longitude: -181, name: "Nowhere") }
        provider.refresh()
        XCTAssertEqual(provider.fix.source, .timeZone)
        provider.manual = { AppSettings.ManualLocation(latitude: -90, longitude: 180, name: "Edge") }
        provider.refresh()
        XCTAssertEqual(provider.fix.source, .manual, "the range limits themselves are valid")
        XCTAssertFalse(AppSettings.ManualLocation(latitude: .nan, longitude: 0, name: "x").isValid)
        XCTAssertFalse(AppSettings.ManualLocation(latitude: 0, longitude: .infinity, name: "x").isValid)
    }
}
