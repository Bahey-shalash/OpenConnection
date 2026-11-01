import PortsTestSupport
import XCTest
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionKit
import PolicyWire

// MARK: world map

@MainActor final class GeoMapTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func group(
        _ key: String, kind: String = "located", country: String? = nil, city: String? = nil, lat: Double? = nil, lon: Double? = nil, connections: Int = 1,
        denied: Int = 0, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0
    ) -> [String: Any] {
        var loc: [String: Any] = ["kind": kind]
        if let country { loc["countryCode"] = country }
        if let city { loc["city"] = city }
        if let lat { loc["latitude"] = lat }
        if let lon { loc["longitude"] = lon }
        return [
            "key": key, "location": loc, "connections": connections, "activeConnections": 0, "allowed": connections - denied, "denied": denied,
            "bytesIn": bytesIn, "bytesOut": bytesOut, "lastSeen": Int64(now.timeIntervalSince1970)
        ]
    }
    static func summary(_ groups: [[String: Any]], database: Bool = true, truncated: Bool = false) throws -> TrafficGeoSummary {
        try FakeBackend.decode([
            "windowSeconds": 3600, "groupBy": "location", "groups": groups, "totalConnections": groups.count, "truncated": truncated,
            "databaseAvailable": database, "attribution": "IP Geolocation by DB-IP", "attributionURL": "https://db-ip.com"
        ])
    }
    func standard() throws -> TrafficGeoSummary {
        try Self.summary([
            Self.group("DE||Berlin", country: "DE", city: "Berlin", lat: 52.5, lon: 13.4, connections: 3, bytesIn: 9_000, bytesOut: 1_000),
            Self.group("US||Ashburn", country: "US", city: "Ashburn", lat: 39.0, lon: -77.5, connections: 2, denied: 2, bytesIn: 400, bytesOut: 100),
            Self.group("local", kind: "localNetwork", connections: 4, bytesIn: 50),
            Self.group("unknown", kind: "unknown")
        ])
    }
    func testMarkersAreOrderedByBytesAndSplitIntoPlacedAndUnplaced() async throws {
        let source = FakeTraffic()
        source.geo = try standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertEqual(geo.markers.map(\.id), ["DE||Berlin", "US||Ashburn", "local", "unknown"])
        XCTAssertEqual(geo.placed.map(\.id), ["DE||Berlin", "US||Ashburn"])
        XCTAssertEqual(Set(geo.unplaced.map(\.id)), ["local", "unknown"])
        XCTAssertEqual(geo.unplaced.map(\.title).sorted(), ["Local Network", "Unknown Location"])
        XCTAssertTrue(geo.markers[1].onlyDenied)
        XCTAssertFalse(geo.markers[0].onlyDenied)
        XCTAssertTrue(geo.markers[0].title.hasPrefix("Berlin"))
    }
    func testTheWindowFollowsTheRangeAndOtherUsersAreAskedForOnlyOnRequest() async throws {
        let source = FakeTraffic()
        source.geo = try standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .fiveMinutes, userScope: .own)
        XCTAssertEqual(source.lastGeoQuery?.windowSeconds, 300)
        XCTAssertNil(source.lastGeoQuery?.includeOtherUsers)
        XCTAssertEqual(source.lastGeoQuery?.groupBy, .location)
        await geo.refresh(range: .all, userScope: .all)
        XCTAssertEqual(source.lastGeoQuery?.windowSeconds, TrafficWindow.maximumSeconds, "All time is the service's longest window")
        XCTAssertEqual(source.lastGeoQuery?.includeOtherUsers, true)
    }
    func testMarkerSizeGrowsWithBytesWithinLimits() {
        XCTAssertEqual(GeoMapModel.radius(bytes: 0, maximum: 100), 7)
        XCTAssertEqual(GeoMapModel.radius(bytes: 100, maximum: 100), 30)
        XCTAssertEqual(GeoMapModel.radius(bytes: 25, maximum: 100), 7 + 23 * 0.5, accuracy: 0.001)
        XCTAssertEqual(GeoMapModel.radius(bytes: 5, maximum: 0), 7)
        XCTAssertLessThan(GeoMapModel.radius(bytes: 10, maximum: 1_000), GeoMapModel.radius(bytes: 500, maximum: 1_000))
    }
    func testSelectingAPlaceFiltersTheConnectionList() async throws {
        let berlin: [String: Any] = ["kind": "located", "countryCode": "DE", "city": "Berlin", "latitude": 52.5, "longitude": 13.4]
        let ashburn: [String: Any] = ["kind": "located", "countryCode": "US", "city": "Ashburn", "latitude": 39.0, "longitude": -77.5]
        let traffic = FakeTraffic()
        let t = Int64(Self.now.timeIntervalSince1970)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: t - 10, location: berlin),
            try FakeTraffic.row("b", process: "/usr/bin/curl", host: "b.example.com", domain: "example.com", lastSeen: t - 10, location: ashburn),
            try FakeTraffic.row("c", process: "/usr/bin/curl", host: "c.example.com", domain: "example.com", lastSeen: t - 10)
        ]
        traffic.geo = try standard()
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        m.feed.clock = ManualClock(now: Self.now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        m.geo.visible = true
        await m.refresh()
        XCTAssertEqual(m.records.count, 3)
        XCTAssertEqual(m.feed.connections.first { $0.id == "a" }?.location?.city, "Berlin")
        XCTAssertEqual(GeoMapModel.caption(for: m.feed.connections.first { $0.id == "a" }?.location), m.geo.markers.first { $0.id == "DE||Berlin" }?.title)
        XCTAssertNil(GeoMapModel.caption(for: m.feed.connections.first { $0.id == "c" }?.location))
        m.geo.toggle("DE||Berlin")
        XCTAssertEqual(m.records.map(\.id), ["a"])
        m.geo.toggle("US||Ashburn", extend: true)
        XCTAssertEqual(Set(m.records.map(\.id)), ["a", "b"])
        m.geo.toggle("US||Ashburn")  // toggling a selected place removes it
        XCTAssertEqual(m.records.map(\.id), ["a"])
        m.geo.clearSelection()
        XCTAssertEqual(m.records.count, 3)
    }
    func testASelectedPlaceThatDisappearsIsDropped() async throws {
        let source = FakeTraffic()
        source.geo = try standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        geo.toggle("US||Ashburn")
        source.geo = try Self.summary([Self.group("DE||Berlin", country: "DE", city: "Berlin", lat: 52.5, lon: 13.4)])
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertFalse(geo.hasSelection)
    }
    func testNoDatabaseAndFailuresAreExplainedAndTheAttributionIsAlwaysAvailable() async throws {
        let source = FakeTraffic()
        source.geo = try Self.summary([Self.group("local", kind: "localNetwork", connections: 2)], database: false, truncated: true)
        let geo = GeoMapModel()
        geo.source = source
        XCTAssertEqual(geo.attribution, "IP Geolocation by DB-IP")
        XCTAssertEqual(geo.attributionURL.absoluteString, "https://db-ip.com")
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertFalse(geo.databaseAvailable)
        XCTAssertTrue(geo.status.contains("no location database"))
        XCTAssertTrue(geo.status.contains("most recent"))
        source.failure = StoreError.invalid("boom")
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertTrue(geo.status.contains("could not be read"))
        let plain = GeoMapModel()
        await plain.refresh(range: .hour, userScope: .own)
        XCTAssertNil(plain.summary)
    }
    func testASourceWithoutLocationsRefusesTheSummary() async {
        struct Plain: TrafficSource {
            func overview() async throws -> TrafficOverview { throw StoreError.invalid("x") }
            func connections(_ q: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { [] }
            func series(_ q: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { [] }
            func hide(flowIDs: [String]) async throws -> HideResult { throw StoreError.invalid("x") }
        }
        let geo = GeoMapModel()
        geo.source = Plain()
        await geo.refresh(range: .hour, userScope: .own)
        XCTAssertTrue(geo.status.contains("does not offer"))
    }
    func testAttributionAppearsInTheBundleCatalogAndAboutText() {
        XCTAssertEqual(GeoAttribution.text, "IP Geolocation by DB-IP")
        XCTAssertEqual(GeoAttribution.licenseURL.absoluteString, "https://creativecommons.org/licenses/by/4.0/")
    }
}
