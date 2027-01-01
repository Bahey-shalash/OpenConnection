import Foundation
import PolicyService
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

extension MonitorScreenModelTests {
    @Test("the direction filters are offered only when a row has a direction")
    func directionFiltersAreOfferedOnlyWhenARowHasADirection() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = MonitorScreenModel()
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("a", process: "/bin/a", host: nil, domain: nil, lastSeen: Int64(now.timeIntervalSince1970))]
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        model.feed.readPreferences = { prefs }
        await model.refresh()
        #expect(model.availableFilters == [.all, .allowed, .denied], "rows from before the store kept the direction")
        traffic.rows[0].direction = .outgoing
        await model.refresh()
        #expect(model.availableFilters == MonitorFilter.allCases)
        traffic.rows[0].direction = .incoming
        await model.refresh()
        model.toggleFilter(.incoming)
        #expect(model.records.map(\.id) == ["a"])
        traffic.rows = []
        await model.refresh()
        #expect(model.availableFilters.contains(.incoming), "the filter in use stays on the list, or nothing shows that it is on")
        model.toggleFilter(.incoming)
        model.feed.source = nil
        let local = MonitorScreenModel()
        #expect(local.availableFilters.count == 3)
    }

    @Test("a filter also narrows the chart, the map and its number")
    func filterAlsoNarrowsTheChartAndTheMap() async throws {
        let now = GeoMapFakes.now
        let at = Int64(now.timeIntervalSince1970)
        let model = MonitorScreenModel(clock: ManualClock(now: now))
        let berlin: [String: Any] = ["kind": "located", "countryCode": "DE", "city": "Berlin", "latitude": 52.5, "longitude": 13.4]
        let ashburn: [String: Any] = ["kind": "located", "countryCode": "US", "city": "Ashburn", "latitude": 39.0, "longitude": -77.5]
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row("in", process: "/bin/a", host: nil, domain: nil, lastSeen: at, bytesIn: 40, bytesOut: 4, location: berlin),
            try FakeTraffic.row(
                "out", process: "/bin/b", host: nil, domain: nil, outcome: .denied, lastSeen: at - 60, bytesIn: 500, bytesOut: 50, location: ashburn)
        ]
        traffic.rows[0].direction = .incoming
        traffic.rows[1].direction = .outgoing
        traffic.geo = try GeoMapFakes.standard()
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        await model.refresh()
        #expect(model.chart == model.feed.chart)
        #expect(model.geo.markers.count == 4, "without a filter the service's own sums")
        model.geo.toggle("DE||Berlin")
        model.toggleFilter(.incoming)
        #expect(model.geo.markers.map(\.id) == ["DE||Berlin"])
        #expect(model.geo.markers.first?.bytesIn == 40 && model.geo.markers.first?.connections == 1)
        #expect(model.records.map(\.id) == ["in"], "the place that was picked stays picked")
        #expect(model.geo.caption == tr("%lld connections", count: 1))
        model.mapOnHome = true
        #expect(model.geo.markers.count == 4, "Home's map knows no filter")
    }

    @Test("a look at Home, whose map covers one day, does not take back a place picked on the Map")
    func aLookAtHomeKeepsThePickedPlace() async throws {
        let model = MonitorScreenModel(clock: ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000)))
        let traffic = FakeTraffic()
        traffic.geo = try GeoMapFakes.standard()
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        await model.refresh()
        model.geo.toggle("DE||Berlin")
        // Nothing went to Berlin in the last day.
        traffic.geo?.groups.removeAll { $0.key == "DE||Berlin" }
        model.geo.visible = false
        model.mapOnHome = true
        await model.refresh()
        model.mapOnHome = false
        #expect(model.geo.selection == ["DE||Berlin"])
    }

    /// The map said 76 connections of a place while the list beside it held 5: it only holds the newest of all.
    @Test("a picked place says when the list holds only the newest of its connections")
    func pickedPlaceSaysWhenTheListIsCut() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = MonitorScreenModel(clock: ManualClock(now: now))
        let berlin: [String: Any] = ["kind": "located", "countryCode": "DE", "city": "Berlin", "latitude": 52.5, "longitude": 13.4]
        let traffic = FakeTraffic()
        traffic.rows = try (0..<MonitorFeed.mostConnections).map {
            try FakeTraffic.row("c\($0)", process: "/bin/a", host: nil, domain: nil, lastSeen: Int64(now.timeIntervalSince1970), location: berlin)
        }
        traffic.geo = try GeoMapFakes.standard()
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        await model.refresh()
        #expect(!model.placeListIsCut, "no place is picked")
        model.geo.toggle("DE||Berlin")
        #expect(model.placeListIsCut)
        #expect(model.placeListNote == tr("Only the newest connections are listed here. The map counts all of them."))
        // The map has a limit too, and the line under it says so.
        traffic.geo?.truncated = true
        await model.refresh()
        #expect(model.placeListNote == tr("Only the newest connections are listed here. The map counts more of them, but not all."))
        model.toggleFilter(.incoming)
        #expect(!model.placeListIsCut, "with a filter the map counts the list's own connections")
    }

    /// Single connections are kept for three days, the sums for good. Over a month the Summary told the three days' traffic as the month's.
    @Test("a range that reaches behind the kept connections says that the list is not whole")
    func longRangeSaysThatItsListIsNotWhole() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let model = MonitorScreenModel(clock: ManualClock(now: now))
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("c", process: "/bin/a", host: "a.example", domain: "a.example", lastSeen: Int64(now.timeIntervalSince1970))]
        model.feed.trafficSource = traffic
        var prefs = AppSettings.Monitor()
        prefs.range = .day
        model.feed.readPreferences = { prefs }
        await model.refresh()
        #expect(!model.listIsCut, "a day's connections are all kept")
        prefs.range = .month
        await model.refresh()
        #expect(model.listIsCut)
        #expect(model.totals.sent == 120 && model.totals.received == 1_200, "what the chart beside it adds up to")
        model.toggleFilter(.outgoing)
        #expect(model.listIsCut, "no filter brings the older ones back")
    }

    @Test("only traffic from before the kept connections makes a long range's list incomplete")
    func freshHistoryIsWhole() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func bar(daysAgo: Double, _ bytes: UInt64) -> ChartPoint { ChartPoint(date: now.addingTimeInterval(-daysAgo * 86_400), sent: bytes, received: 0) }
        func seen(daysAgo: Double) -> [MonitorConnection] {
            let first = now.addingTimeInterval(-daysAgo * 86_400)
            return [MonitorConnection(id: "c", processPath: "/bin/a", remoteAddress: "192.0.2.1", outcome: .allowed, firstSeen: first, lastSeen: now)]
        }
        #expect(![ChartPoint]().reachesBehindConnections([], now: now))
        #expect(![bar(daysAgo: 20, 0), bar(daysAgo: 10, 0), bar(daysAgo: 1, 5)].reachesBehindConnections(seen(daysAgo: 1), now: now))
        #expect([bar(daysAgo: 20, 5), bar(daysAgo: 10, 0), bar(daysAgo: 1, 5)].reachesBehindConnections(seen(daysAgo: 1), now: now))
        // One bar over ten days: new traffic alone, or older too.
        #expect(![bar(daysAgo: 10, 5)].reachesBehindConnections(seen(daysAgo: 1), now: now))
        #expect([bar(daysAgo: 10, 5)].reachesBehindConnections(seen(daysAgo: 2.9), now: now))
    }

    @Test("bars from single connections add up to them and carry what was blocked")
    func barsFromSingleConnections() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let like = (0..<6).map { ChartPoint(date: start.addingTimeInterval(Double($0) * 60), sent: 9_999, received: 9_999) }
        func connection(_ id: String, from: TimeInterval, to: TimeInterval, _ outcome: MonitorOutcome = .allowed) -> MonitorConnection {
            MonitorConnection(
                id: id, processPath: "/bin/a", remoteAddress: "192.0.2.1", outcome: outcome, firstSeen: start.addingTimeInterval(from),
                lastSeen: start.addingTimeInterval(to), sent: 100, received: 200)
        }
        let bars = MonitorAggregator.chart(of: [connection("a", from: 0, to: 119), connection("b", from: 300, to: 310, .denied)], like: like)
        #expect(bars.map(\.date) == like.map(\.date))
        #expect(bars.reduce(0) { $0 + $1.sent } == 200 && bars.reduce(0) { $0 + $1.received } == 400)
        #expect(bars[0].sent > 0 && bars[1].sent > 0 && bars[2].sent == 0 && bars[5].sent == 100)
        #expect(bars.map(\.denied) == [0, 0, 0, 0, 0, 1])
        #expect(MonitorAggregator.chart(of: [], like: []).isEmpty)
    }

    @Test("a filter that leaves nothing at a picked place empties the list instead of dropping the pick")
    func aFilterDoesNotDropThePickedPlace() async throws {
        let now = GeoMapFakes.now
        let at = Int64(now.timeIntervalSince1970)
        let model = MonitorScreenModel(clock: ManualClock(now: now))
        let berlin: [String: Any] = ["kind": "located", "countryCode": "DE", "city": "Berlin", "latitude": 52.5, "longitude": 13.4]
        let ashburn: [String: Any] = ["kind": "located", "countryCode": "US", "city": "Ashburn", "latitude": 39.0, "longitude": -77.5]
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row("fine", process: "/bin/a", host: nil, domain: nil, lastSeen: at, location: berlin),
            try FakeTraffic.row("stopped", process: "/bin/b", host: nil, domain: nil, outcome: .denied, lastSeen: at, location: ashburn)
        ]
        traffic.geo = try GeoMapFakes.standard()
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        await model.refresh()
        model.geo.toggle("DE||Berlin")
        model.toggleFilter(.denied)
        #expect(model.records.isEmpty, "nothing was blocked in Berlin")
        #expect(model.rows.isEmpty)
        // With the log in the map's place, closing every window lets go of the places, and the next one does not ask for them again.
        model.geo.visible = false
        model.geo.rest()
        await model.refresh()
        #expect(model.records.isEmpty, "the pick still holds")
    }
}

/// The list holds the newest connections only, and a busy day has far more than that.
@MainActor struct MonitorNarrowedCutListTests {
    private func model() throws -> MonitorScreenModel {
        let now = GeoMapFakes.now
        let at = Int64(now.timeIntervalSince1970)
        let model = MonitorScreenModel(clock: ManualClock(now: now))
        let traffic = FakeTraffic()
        traffic.narrowsAndCuts = true
        traffic.rows = try (0..<1000).map { try FakeTraffic.row("new\($0)", process: "/bin/a", host: "a.example.com", domain: nil, lastSeen: at - 1) }
        traffic.rows.append(
            try FakeTraffic.row("old blocked", process: "/bin/b", host: "ads.example.net", domain: nil, outcome: .denied, lastSeen: at - 600))
        traffic.rows[1000].direction = .incoming
        traffic.rows.append(
            try FakeTraffic.row("old", process: "/bin/c", host: "quiet.example.org", domain: nil, lastSeen: at - 700, address: "192.0.2.7"))
        model.feed.trafficSource = traffic
        var prefs = AppSettings.Monitor()
        prefs.range = .day
        model.feed.readPreferences = { prefs }
        return model
    }

    @Test("Denied shows the blocked connections that are older than the newest thousand")
    func deniedReachesBehindTheCut() async throws {
        let model = try model()
        await model.refresh()
        model.filter = .denied
        await model.refresh()
        #expect(model.records.map(\.id) == ["old blocked"])
        model.filter = .all
        await model.refresh()
        #expect(model.records.count == 1000)
    }

    @Test("a search for a site finds it behind the newest thousand")
    func siteSearchReachesBehindTheCut() async throws {
        let model = try model()
        model.search = "Quiet.example"
        await model.refresh()
        #expect(model.records.map(\.id) == ["old"])
    }

    @Test("a search for an app or an address finds it behind the newest thousand", arguments: ["/bin/c", "N/C", "192.0.2."])
    func programSearchReachesBehindTheCut(text: String) async throws {
        let model = try model()
        model.search = text
        await model.refresh()
        #expect(model.records.map(\.id) == ["old"])
    }

    @Test("Incoming shows the connections that are older than the newest thousand")
    func incomingReachesBehindTheCut() async throws {
        let model = try model()
        model.filter = .incoming
        await model.refresh()
        #expect(model.records.map(\.id) == ["old blocked"])
    }

    @Test("the summary of a cut list has the sums of the whole range, and the log says that it is cut", .publicSuffixList, .shippedCatalogue())
    func theSummaryIsOfTheWholeRange() async throws {
        let model = try model()
        await model.refresh()
        #expect(model.listIsCut)
        #expect(model.totals.received == model.feed.chart.reduce(0) { $0 + $1.received } && model.totals.received > 0)
        let one = model.logEntries(limitTo: ["new1"])
        #expect(model.logSubtitle(of: one, limitTo: ["new1"]) == "The newest connection (1), to 1 site")
        // Every blocked connection is in the list, so it is the better source.
        model.filter = .denied
        await model.refresh()
        #expect(!model.listIsCut && model.totals.denied == 1)
    }

    @Test("the map says that connections were left out only when some were", .shippedCatalogue())
    func theMapSaysWhatWasLeftOut() async throws {
        let model = try model()
        let places = FakeTraffic()
        places.geo = try GeoMapFakes.standard()
        model.geo.source = places
        model.geo.visible = true
        model.filter = .denied
        await model.refresh()
        #expect(model.geo.caption == "1 connection")
        model.filter = .all
        model.onlyPrivateRelay = true
        await model.refresh()
        #expect(model.geo.caption == "0 connections. Only the most recent connections were examined.")
    }
}
