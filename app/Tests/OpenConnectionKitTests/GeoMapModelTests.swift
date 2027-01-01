import AgentClient
import Foundation
import Observation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// The world map's model: the markers and how they split, the window, the selection and what it filters, and the messages.
@MainActor struct GeoMapModelTests {
    private func summary(_ groups: [[String: Any]], database: Bool = true, truncated: Bool = false) throws -> TrafficGeoSummary {
        try GeoMapFakes.summary(groups, database: database, truncated: truncated)
    }

    /// The notice covered the map, with the pin of the Local Network and its connections on it.
    @Test("a map with only the Local Network shows something", arguments: [true, false])
    func localNetworkIsSomethingToShow(database: Bool) async throws {
        let source = FakeTraffic()
        let geo = GeoMapModel()
        geo.source = source
        source.geo = try summary([], database: database)
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.showsNothing)
        source.geo = try summary([GeoMapFakes.group("local", kind: "localNetwork", connections: 5)], database: database)
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.placed.isEmpty && !geo.showsNothing)
    }

    @Test("markers are ordered by bytes and split into placed and unplaced")
    func markersAreOrderedByBytesAndSplitIntoPlacedAndUnplaced() async throws {
        let source = FakeTraffic()
        source.geo = try GeoMapFakes.standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.markers.map(\.id) == ["DE||Berlin", "US||Ashburn", "local", "unknown"])
        #expect(geo.placed.map(\.id) == ["DE||Berlin", "US||Ashburn"])
        #expect(Set(geo.unplaced.map(\.id)) == ["local", "unknown"])
        #expect(geo.unplaced.map(\.title).sorted() == ["Local Network", "Unknown Location"])
        #expect(geo.markers[1].onlyDenied)
        #expect(!geo.markers[0].onlyDenied)
        #expect(geo.markers[0].title.hasPrefix("Berlin"))
    }

    /// MapKit drew everything again for each poll, every few seconds, with nothing new to show.
    @Test("a poll that brings nothing new changes nothing the map observes")
    func pollThatBringsNothingNewChangesNothingTheMapObserves() async throws {
        let source = FakeTraffic()
        source.geo = try GeoMapFakes.standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        geo.toggle("DE||Berlin")
        let changed = Changed()
        withObservationTracking {
            _ = (geo.markers, geo.status, geo.selection)
        } onChange: {
            changed.set()
        }
        await geo.refresh(range: .hour, userScope: .own)
        #expect(!changed.isSet)
        source.geo = try summary([GeoMapFakes.group("local", kind: "localNetwork", connections: 5)])
        await geo.refresh(range: .hour, userScope: .own)
        #expect(changed.isSet, "new places do reach the map")
        #expect(geo.selection.isEmpty)
    }
    private final class Changed: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    @Test("the window follows the range and other users are asked for only on request")
    func windowFollowsTheRangeAndOtherUsersAreAskedForOnlyOnRequest() async throws {
        let source = FakeTraffic()
        source.geo = try GeoMapFakes.standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .fiveMinutes, userScope: .own)
        #expect(source.lastGeoQuery?.windowSeconds == 300)
        #expect(source.lastGeoQuery?.includeOtherUsers == nil)
        #expect(source.lastGeoQuery?.groupBy == .location)
        await geo.refresh(range: .all, userScope: .all)
        #expect(source.lastGeoQuery?.windowSeconds == TrafficWindow.maximumSeconds, "All time is the service's longest window")
        #expect(source.lastGeoQuery?.includeOtherUsers == true)
    }

    @Test("a marker grows with its bytes within limits")
    func markerSizeGrowsWithBytesWithinLimits() {
        #expect(GeoMapModel.radius(bytes: 0, maximum: 100) == 7)
        #expect(GeoMapModel.radius(bytes: 100, maximum: 100) == 30)
        #expect(abs(GeoMapModel.radius(bytes: 25, maximum: 100) - (7 + 23 * 0.5)) <= 0.001)
        #expect(GeoMapModel.radius(bytes: 5, maximum: 0) == 7)
        #expect(GeoMapModel.radius(bytes: 10, maximum: 1_000) < GeoMapModel.radius(bytes: 500, maximum: 1_000))
    }

    @Test("selecting a place filters the connection list")
    func selectingAPlaceFiltersTheConnectionList() async throws {
        let berlin: [String: Any] = ["kind": "located", "countryCode": "DE", "city": "Berlin", "latitude": 52.5, "longitude": 13.4]
        let ashburn: [String: Any] = ["kind": "located", "countryCode": "US", "city": "Ashburn", "latitude": 39.0, "longitude": -77.5]
        let traffic = FakeTraffic()
        let t = Int64(GeoMapFakes.now.timeIntervalSince1970)
        traffic.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "a.example.com", domain: "example.com", lastSeen: t - 10, location: berlin),
            try FakeTraffic.row("b", process: "/usr/bin/curl", host: "b.example.com", domain: "example.com", lastSeen: t - 10, location: ashburn),
            try FakeTraffic.row("c", process: "/usr/bin/curl", host: "c.example.com", domain: "example.com", lastSeen: t - 10)
        ]
        traffic.geo = try GeoMapFakes.standard()
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        m.feed.clock = ManualClock(now: GeoMapFakes.now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        m.geo.visible = true
        await m.refresh()
        #expect(m.records.count == 3)
        #expect(m.feed.connections.first { $0.id == "a" }?.location?.city == "Berlin")
        #expect(GeoMapModel.caption(for: m.feed.connections.first { $0.id == "a" }?.location) == m.geo.markers.first { $0.id == "DE||Berlin" }?.title)
        #expect(GeoMapModel.caption(for: m.feed.connections.first { $0.id == "c" }?.location) == nil)
        m.geo.toggle("DE||Berlin")
        #expect(m.records.map(\.id) == ["a"])
        m.geo.toggle("US||Ashburn", extend: true)
        #expect(Set(m.records.map(\.id)) == ["a", "b"])
        m.geo.toggle("US||Ashburn")  // toggling a selected place removes it
        #expect(m.records.map(\.id) == ["a"])
        m.geo.clearSelection()
        #expect(m.records.count == 3)
    }

    @Test("a selected place that disappears is dropped")
    func selectedPlaceThatDisappearsIsDropped() async throws {
        let source = FakeTraffic()
        source.geo = try GeoMapFakes.standard()
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        geo.toggle("US||Ashburn")
        source.geo = try summary([GeoMapFakes.group("DE||Berlin", country: "DE", city: "Berlin", lat: 52.5, lon: 13.4)])
        await geo.refresh(range: .hour, userScope: .own)
        #expect(!geo.hasSelection)
    }

    /// The line counted every connection, and the places beside it added up to fewer: those where all was blocked were left out first.
    @Test("the line under the map says when it does not show every place")
    func leftOutPlacesAreToldOf() async throws {
        let source = FakeTraffic()
        let groups = [GeoMapFakes.group("a", country: "DE", connections: 5, bytesIn: 9), GeoMapFakes.group("b", country: "FR", connections: 2)]
        source.geo = try GeoMapFakes.summary(groups, connections: 300)
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .day, userScope: .own)
        #expect(geo.caption == "300 connections. Only the 2 places with the most traffic are shown.")
        source.geo = try GeoMapFakes.summary(groups, truncated: true, connections: 300)
        await geo.refresh(range: .day, userScope: .own)
        #expect(
            geo.caption == "300 connections. Only the most recent connections were examined. Only the 2 places with the most traffic are shown.")
        source.geo = try GeoMapFakes.summary(groups, connections: 7)
        await geo.refresh(range: .day, userScope: .own)
        #expect(geo.caption == "7 connections", "every place is on the map")
    }

    @Test("a missing database and a failure are explained, and the attribution is always available")
    func noDatabaseAndFailuresAreExplainedAndTheAttributionIsAlwaysAvailable() async throws {
        let source = FakeTraffic()
        source.geo = try summary([GeoMapFakes.group("local", kind: "localNetwork", connections: 2)], database: false, truncated: true)
        let geo = GeoMapModel()
        geo.source = source
        #expect(geo.attribution == "IP Geolocation by DB-IP")
        #expect(geo.attributionURL.absoluteString == "https://db-ip.com")
        await geo.refresh(range: .hour, userScope: .own)
        #expect(!geo.databaseAvailable)
        #expect(geo.status.contains("no location database"))
        #expect(geo.status.contains("most recent"))
        source.failure = StoreError.invalid("boom")
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.status.contains("could not be read"))
        let plain = GeoMapModel()
        await plain.refresh(range: .hour, userScope: .own)
        #expect(plain.summary == nil)
    }

    @Test("a source without locations refuses the summary")
    func sourceWithoutLocationsRefusesTheSummary() async {
        struct Plain: TrafficSource {
            func overview() async throws -> TrafficOverview { throw StoreError.invalid("x") }
            func connections(_ q: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { [] }
            func series(_ q: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { [] }
            func hide(flowIDs: [String]) async throws -> HideResult { throw StoreError.invalid("x") }
        }
        let geo = GeoMapModel()
        geo.source = Plain()
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.status.contains("does not offer"))
    }

    /// Pins invariants.md U04 and U05: the places are ordered by bytes (the first eight carry city pills) and a place without
    /// coordinates is a pill of its own that selects like a pin.
    @Test("places without coordinates are selectable pills and the first eight placed are the busiest")
    func placesWithoutCoordinatesAreSelectablePillsAndTheFirstEightPlacedAreTheBusiest() async throws {
        let source = FakeTraffic()
        var groups: [[String: Any]] = []
        for i in 0..<10 {
            groups.append(
                GeoMapFakes.group(
                    "P\(i)", country: "DE", city: "City\(i)", lat: 50 + Double(i), lon: 8, connections: 1, bytesIn: UInt64(100 + i * 10)))
        }
        groups.append(GeoMapFakes.group("local", kind: "localNetwork", connections: 4, bytesIn: 5))
        source.geo = try summary(groups)
        let geo = GeoMapModel()
        geo.source = source
        await geo.refresh(range: .hour, userScope: .own)
        #expect(geo.placed.prefix(8).map(\.id) == (0..<8).map { "P\(9 - $0)" }, "the busiest eight come first")
        #expect(geo.unplaced.map(\.id) == ["local"])
        geo.toggle("local")
        #expect(geo.selectedPlaces == [TrafficLocation.local.place])
        geo.toggle("P9", extend: true)
        #expect(geo.selection == ["local", "P9"], "Command-click extends the selection")
        geo.toggle("P1")
        #expect(geo.selection == ["P1"], "a plain click replaces it")
    }

    @Test("two servers in one city are one place, for the map, the list and a picked row, though their coordinates differ")
    func serversOfOneCityAreOnePlace() {
        func at(_ latitude: Double, _ city: String = "Marseille") -> TrafficLocation {
            TrafficLocation(kind: .located, countryCode: "FR", region: "Provence", city: city, latitude: latitude, longitude: 5.37)
        }
        #expect(at(43.30).place == at(43.29).place && at(43.30).place != at(43.30, "Aix").place)
        #expect(TrafficLocation.local.place != TrafficLocation.unknown.place)
        let connections = [at(43.30), at(43.29)].map { place in
            var c = MonitorConnection(id: "\(place.latitude ?? 0)", processPath: "/bin/x", remoteAddress: "203.0.113.1", firstSeen: GeoMapFakes.now)
            c.location = place
            return c
        }
        let markers = GeoMapModel.markers(of: connections, databaseAvailable: true)
        #expect(markers.map(\.connections) == [2])
        let focus = GeoMapFocus(placed: markers, highlighted: [at(43.29).place], selection: [], closeUp: true)
        #expect(focus.highlightedMarkers.count == 1)
    }

    @Test(
        "the map window of each range",
        arguments: [
            (MonitorRange.fiveMinutes, Int64(300)), (.hour, 3_600), (.day, 86_400), (.week, 604_800), (.month, 2_592_000), (.year, 31_536_000),
            (.all, TrafficWindow.maximumSeconds)
        ])
    func mapWindowOfEachRange(range: MonitorRange, seconds: Int64) {
        #expect(GeoMapModel.windowSeconds(for: range) == seconds, "\(range)")
    }
}
