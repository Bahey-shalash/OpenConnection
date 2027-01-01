import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

private struct PlacesGeo: GeoLocationProviding {
    var places: [String: TrafficLocation]
    func location(forAddress address: String) -> TrafficLocation? { places[address] }
}
private let zurich = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Zurich", latitude: 47.37, longitude: 8.54)
private let bern = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Bern", city: "Bern", latitude: 46.95, longitude: 7.45)
private let tokyo = TrafficLocation(kind: .located, countryCode: "JP", continentCode: "AS", region: "Tokyo", city: "Tokyo", latitude: 35.69, longitude: 139.69)
private let places = ["198.51.100.1": zurich, "198.51.100.2": zurich, "198.51.100.3": bern, "203.0.113.9": tokyo]

extension TrafficStatsHubTests {
    struct Rig {
        let hub: TrafficStatsHub
        let clock: MutableClock
        let directory: URL
    }

    func decision(
        _ id: String, process: String, host: String, address: String, user: UInt32 = 501, action: Action = .allow, rule: String? = nil, at: Date
    ) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: process), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
            verifiedHostnames: [host], timestamp: at)
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: action, ruleID: rule, reason: "t", hideFromMonitor: false), source: .policy, at: at)
    }

    func rig() async throws -> Rig {
        let directory = try scratch.privateDirectory()
        let clock = MutableClock(now0.addingTimeInterval(-500 * day))
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 6, count: 32)), durable: false, clock: clock.clock)
        await hub.setGeoProvider(PlacesGeo(places: places))
        func happen(_ id: String, _ process: String, _ host: String, _ address: String, bytes: UInt64, action: Action = .allow, user: UInt32 = 501) async {
            hub.decisionMade(decision(id, process: process, host: host, address: address, user: user, action: action, at: clock.now))
            hub.recordTraffic(userID: user, flowID: id, bytesIn: bytes, bytesOut: 0, closed: true)
            await hub.drain()
        }
        await happen("a", curl, "a.example", "198.51.100.1", bytes: 1_000)
        clock.advance(460 * day)
        await happen("b", curl, "a.example", "203.0.113.9", bytes: 2_000)
        await happen("c", safari, "b.example", "198.51.100.3", bytes: 3_000, action: .deny)
        clock.advance(30 * day)
        await happen("d", curl, "a.example", "198.51.100.2", bytes: 4_000)
        clock.advance(10 * day)
        await happen("e", safari, "c.example", "192.0.2.5", bytes: 5)
        #expect(clock.now == now0)
        return Rig(hub: hub, clock: clock, directory: directory)
    }

    func bytes(_ r: Rig, _ dimension: TrafficDimension, window: Int64?) async throws -> [String: UInt64] {
        let ranks = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: dimension, windowSeconds: window, limit: 100))
        return Dictionary(uniqueKeysWithValues: ranks.map { ($0.name, $0.totals.bytesIn) })
    }

    func summary(_ r: Rig, window: Int64, _ change: (inout TrafficGeoSummaryQuery) -> Void = { _ in }) async throws -> TrafficGeoSummary {
        var query = TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .location, limit: 100)
        change(&query)
        return try await r.hub.geoSummary(viewer: 501, includeOtherUsers: false, query)
    }

    func destinations(_ r: Rig, others: Bool = false, _ change: (inout TrafficDestinationsQuery) -> Void = { _ in }) async throws
        -> [TrafficDestinationRow]
    {
        var query = TrafficDestinationsQuery()
        change(&query)
        return try await r.hub.destinations(viewer: 501, includeOtherUsers: others, query)
    }

    @Test("the window of a top list is nil or up to a thousand years")
    func theWindowOfATopListIsNilOrUpToAThousandYears() async throws {
        let r = try await rig()
        #expect(TrafficWindow.connectionSeconds == HistoryConfiguration.allTime.connectionRetentionSeconds, "what the app tells of the list")
        let ok: [Int64?] = [nil, 1, 2_592_000, 2_592_001, TrafficWindow.maximumSeconds]
        for window in ok { _ = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: window)) }
        let bad: [Int64] = [0, -1, TrafficWindow.maximumSeconds + 1, .max]
        for window in bad {
            await #expect(throws: ServiceError.invalidConfiguration("Invalid top-list query"), "window \(window) accepted") {
                _ = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: window))
            }
        }
    }

    @Test("a long map of one outcome counts only the connections that had it")
    func aLongMapOfOneOutcomeCountsOnlyItsConnections() async throws {
        let r = try await rig()
        r.hub.decisionMade(decision("f", process: curl, host: "a.example", address: "198.51.100.2", action: .deny, at: now0))
        await r.hub.drain()
        let window = TrafficWindow.maximumSeconds
        let denied = try await summary(r, window: window) { $0.outcome = .denied }
        #expect(denied.groups.reduce(0) { $0 + $1.allowed } == 0)
        #expect(denied.groups.reduce(0) { $0 + $1.connections } == 2 && denied.totalConnections == 2)
        #expect(denied.groups.reduce(0) { $0 + $1.bytesIn } == 0, "a refused connection moved nothing")
        let allowed = try await summary(r, window: window) { $0.outcome = .allowed }
        #expect(allowed.groups.reduce(0) { $0 + $1.denied } == 0)
        #expect(allowed.totalConnections == 4)
    }

    @Test("the window of a map is up to a thousand years")
    func theWindowOfAMapIsUpToAThousandYears() async throws {
        let r = try await rig()
        for window in [1, 2_592_000, 2_592_001, TrafficWindow.maximumSeconds] as [Int64] {
            _ = try await r.hub.geoSummary(viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .country, limit: 10))
        }
        for window in [0, -5, TrafficWindow.maximumSeconds + 1] as [Int64] {
            await #expect(throws: ServiceError.invalidConfiguration("Invalid geo summary query"), "window \(window) accepted") {
                _ = try await r.hub.geoSummary(
                    viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .country, limit: 10))
            }
        }
        let nothing = try await r.hub.geoSummary(
            viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: nil, groupBy: .country, limit: 10))
        #expect(nothing.windowSeconds == 3_600, "without a window the map shows the last hour, as before")
    }

    @Test("a top list reads the hour the day and the thirty day tiers")
    func aTopListReadsTheHourTheDayAndTheThirtyDayTiers() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sixtyDays = try await bytes(r, .host, window: 60 * d)
        #expect(sixtyDays == ["a.example": 6_000, "b.example": 3_000, "c.example": 5], "40 days ago is in the day tier")
        let twentyDays = try await bytes(r, .host, window: 20 * d)
        #expect(twentyDays == ["a.example": 4_000, "c.example": 5], "10 days ago is in the hour tier")
        let twoDays = try await bytes(r, .host, window: 2 * d)
        #expect(twoDays == ["c.example": 5])
        let fourHundredFifty = try await bytes(r, .host, window: 450 * d)
        #expect(fourHundredFifty["a.example"] == 6_000, "500 days ago is older than the window, in the 30-day tier")
        let sixHundred = try await bytes(r, .host, window: 600 * d)
        #expect(sixHundred["a.example"] == 7_000, "the 30-day tier answers a window that reaches it")
        let allTime = try await bytes(r, .process, window: nil)
        #expect(allTime == [curl: 7_000, safari: 3_005])
        let thousandYears = try await bytes(r, .process, window: TrafficWindow.maximumSeconds)
        #expect(thousandYears == allTime, "a window as long as the limit sees everything")
    }

    @Test("a series over a long span reads the long tiers and conserves the bytes")
    func aSeriesOverALongSpanReadsTheLongTiersAndConservesTheBytes() async throws {
        let r = try await rig()
        let to = Int64(now0.timeIntervalSince1970)
        let query = TrafficSeriesQuery(dimension: .all, from: to - 600 * 86_400, to: to, step: 30 * 86_400)
        let points = try await r.hub.series(userID: 501, query)
        #expect(points.reduce(0) { $0 + $1.totals.bytesIn } == 10_005, "every byte is in some point")
    }

    @Test("a window longer than the row retention reads the destination table by its last address")
    func aWindowLongerThanTheRowRetentionReadsTheDestinationTableByItsLastAddress() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sixty = try await summary(r, window: 60 * d)
        let keys = sixty.groups.map(\.key)
        #expect(keys == ["CH|Zurich|Zurich", "CH|Bern|Bern", "unknown"], "curl to a.example is in Zurich: its latest address, not the first or the second")
        let zurichGroup = try #require(sixty.groups.first)
        #expect(zurichGroup.connections == 3, "the pair's whole record: all three of its connections")
        #expect(zurichGroup.allowed == 3)
        #expect(zurichGroup.bytesIn == 7_000)
        #expect(zurichGroup.lastSeen == (Int64(now0.timeIntervalSince1970) - 10 * d))
        #expect(zurichGroup.activeConnections == 0)
        #expect(sixty.groups[1].denied == 1)
        #expect(sixty.totalConnections == 5)
        #expect(sixty.windowSeconds == (60 * d))
        #expect(!sixty.truncated)
        #expect(sixty.databaseAvailable)

        let twenty = try await summary(r, window: 20 * d)
        #expect(twenty.groups.map(\.key) == ["CH|Zurich|Zurich", "unknown"], "pairs last seen within the window: b.example was seen 40 days ago")
        let country = try await summary(r, window: 60 * d) { $0.groupBy = .country }
        #expect(country.groups.map(\.key) == ["CH", "unknown"])
        #expect(country.groups.first?.connections == 4)
        let thousand = try await summary(r, window: TrafficWindow.maximumSeconds)
        #expect(thousand.totalConnections == 5)
    }

    @Test("the filters of a long map apply to pairs")
    func theFiltersOfALongMapApplyToPairs() async throws {
        let r = try await rig()
        let d = Int64(day)
        let denied = try await summary(r, window: 60 * d) { $0.outcome = .denied }
        #expect(denied.groups.map(\.key) == ["CH|Bern|Bern"])
        let allowed = try await summary(r, window: 60 * d) { $0.outcome = .allowed }
        #expect(allowed.groups.map(\.key) == ["CH|Zurich|Zurich", "unknown"])
        let program = try await summary(r, window: 60 * d) { $0.process = safari }
        #expect(Set(program.groups.map(\.key)) == ["CH|Bern|Bern", "unknown"])
        let none = try await summary(r, window: 60 * d) { $0.process = "/nowhere" }
        #expect(none.groups.isEmpty)
        let active = try await summary(r, window: 60 * d) { $0.activeOnly = true }
        #expect(active.groups.isEmpty, "only rows can be active; the one recent connection is closed")
    }

    @Test("a window within the row retention still reads the rows")
    func aWindowWithinTheRowRetentionStillReadsTheRows() async throws {
        let r = try await rig()
        let d = Int64(day)
        let threeDays = try await summary(r, window: 3 * d)
        #expect(threeDays.groups.map(\.key) == ["unknown"], "exactly the retention is still rows: only today's connection")
        #expect(threeDays.totalConnections == 1)
        let oneHour = try await summary(r, window: 3_600)
        #expect(oneHour.totalConnections == 1)
    }

    @Test("the list carries the counters the last rule and address and the location")
    func theListCarriesTheCountersTheLastRuleAndAddressAndTheLocation() async throws {
        let r = try await rig()
        let rows = try await destinations(r)
        #expect(rows.map(\.host) == ["c.example", "a.example", "b.example"], "newest first")
        let a = try #require(rows.first { $0.host == "a.example" })
        #expect(a.process == curl)
        #expect(a.connections == 3)
        #expect(a.allowed == 3)
        #expect(a.bytesIn == 7_000)
        #expect(a.firstSeen == (Int64(now0.timeIntervalSince1970) - 500 * 86_400))
        #expect(a.lastSeen == (Int64(now0.timeIntervalSince1970) - 10 * 86_400))
        #expect(a.remoteAddress == "198.51.100.2")
        #expect(a.location == zurich)
        #expect(a.userID == 501)
        #expect(rows.first { $0.host == "b.example" }?.denied == 1)
        #expect(rows.first { $0.host == "b.example" }?.location == bern)
        #expect(rows.first { $0.host == "c.example" }?.location == .unknown, "an address the database does not know")
    }

    @Test("the list is filtered sorted paged and windowed")
    func theListIsFilteredSortedPagedAndWindowed() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sorted = try await destinations(r) { $0.sort = .totalBytesDescending }
        #expect(sorted.map(\.host) == ["a.example", "b.example", "c.example"])
        let first = try await destinations(r) { $0.sort = .firstSeenAscending }
        #expect(first.map(\.host) == ["a.example", "b.example", "c.example"])
        let paged = try await destinations(r) {
            $0.limit = 1
            $0.offset = 1
        }
        #expect(paged.map(\.host) == ["a.example"])
        let twenty = try await destinations(r) { $0.windowSeconds = 20 * d }
        #expect(twenty.map(\.host) == ["c.example", "a.example"], "last seen within the window")
        let program = try await destinations(r) { $0.process = safari }
        #expect(program.count == 2)
        let host = try await destinations(r) { $0.hostContains = "B.EX" }
        #expect(host.map(\.host) == ["b.example"])
        let denied = try await destinations(r) { $0.outcome = .denied }
        #expect(denied.map(\.host) == ["b.example"])
    }

    @Test("the list separates users and shows others only when the caller is allowed to")
    func theListSeparatesUsersAndShowsOthersOnlyWhenTheCallerIsAllowedTo() async throws {
        let r = try await rig()
        r.hub.decisionMade(decision("x", process: curl, host: "a.example", address: "198.51.100.1", user: 777, at: r.clock.now))
        await r.hub.drain()
        let own = try await destinations(r)
        #expect(own.count == 3)
        #expect(own.allSatisfy { $0.userID == 501 })
        let all = try await destinations(r, others: true)
        #expect(all.count == 4, "the other user's pair is a row of its own")
        #expect(all.filter { $0.userID == 777 }.map(\.host) == ["a.example"])
        let other = try await r.hub.destinations(viewer: 888, includeOtherUsers: false, TrafficDestinationsQuery())
        #expect(other.isEmpty, "a user with no history")
    }

    @Test("bad destination queries are refused")
    func badDestinationQueriesAreRefused() async throws {
        let r = try await rig()
        let bad: [(String, (inout TrafficDestinationsQuery) -> Void)] = [
            ("limit 0", { $0.limit = 0 }), ("limit 1001", { $0.limit = 1_001 }), ("offset -1", { $0.offset = -1 }), ("offset", { $0.offset = 1_000_001 }),
            ("window 0", { $0.windowSeconds = 0 }), ("window", { $0.windowSeconds = TrafficWindow.maximumSeconds + 1 })
        ]
        for (name, change) in bad {
            await #expect(throws: ServiceError.invalidConfiguration("Invalid destination query"), "\(name) accepted") {
                _ = try await destinations(r, change)
            }
        }
        for outcome in [TrafficOutcome.unrecorded, .unknown("maybe")] {
            await #expect(throws: ServiceError.invalidConfiguration("Unknown outcome filter"), "\(outcome) accepted") {
                _ = try await destinations(r) { $0.outcome = outcome }
            }
        }
        let widest = try await destinations(r) { $0.windowSeconds = TrafficWindow.maximumSeconds }
        #expect(widest.count == 3)
    }
}
