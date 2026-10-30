import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import XCTest

@testable import PolicyService

private struct PlacesGeo: GeoLocationProviding {
    var places: [String: TrafficLocation]
    func location(forAddress address: String) -> TrafficLocation? { places[address] }
}
private let zurich = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Zurich", latitude: 47.37, longitude: 8.54)
private let bern = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Bern", city: "Bern", latitude: 46.95, longitude: 7.45)
private let tokyo = TrafficLocation(kind: .located, countryCode: "JP", continentCode: "AS", region: "Tokyo", city: "Tokyo", latitude: 35.69, longitude: 139.69)
private let places = ["198.51.100.1": zurich, "198.51.100.2": zurich, "198.51.100.3": bern, "203.0.113.9": tokyo]

/// The raised window limits and the data behind long windows (history-store-design.md, section 2, "The new ranges up to all time"): a top
/// list reads the hour, day and 30-day tiers, a map or a list longer than the row retention reads the destination table.
///
/// One history on a manual clock: 500 days ago the first connection of curl to a.example (Zurich), 40 days ago another one of it from
/// Tokyo and a denied one of Safari to b.example (Bern), 10 days ago a third one of curl to a.example (Zurich again) and now one of
/// Safari to c.example (no place). Connections stay as rows for 3 days only.
final class TrafficLongWindowTests: XCTestCase, @unchecked Sendable {
    private let now0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400
    private let curl = "/usr/bin/curl"
    private let safari = "/Applications/Safari.app"

    private struct Rig {
        let hub: TrafficStatsHub
        let clock: MutableClock
        let directory: URL
    }

    private func decision(
        _ id: String, process: String, host: String, address: String, user: UInt32 = 501, action: Action = .allow, rule: String? = nil, at: Date
    ) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: process), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443,
            verifiedHostnames: [host], timestamp: at)
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: action, ruleID: rule, reason: "t", hideFromMonitor: false), source: .policy, at: at)
    }

    private func rig() async throws -> Rig {
        let directory = try makeTestDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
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
        XCTAssertEqual(clock.now, now0)
        return Rig(hub: hub, clock: clock, directory: directory)
    }

    // MARK: validation

    func testTheWindowOfATopListIsNilOrUpToAThousandYears() async throws {
        let r = try await rig()
        let ok: [Int64?] = [nil, 1, 2_592_000, 2_592_001, TrafficWindow.maximumSeconds]
        for window in ok { _ = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: window)) }
        let bad: [Int64] = [0, -1, TrafficWindow.maximumSeconds + 1, .max]
        for window in bad {
            do {
                _ = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: .process, windowSeconds: window))
                XCTFail("window \(window) accepted")
            } catch { XCTAssertEqual(error as? ServiceError, .invalidConfiguration("Invalid top-list query"), "\(window)") }
        }
    }

    func testTheWindowOfAMapIsUpToAThousandYears() async throws {
        let r = try await rig()
        for window in [1, 2_592_000, 2_592_001, TrafficWindow.maximumSeconds] as [Int64] {
            _ = try await r.hub.geoSummary(viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .country, limit: 10))
        }
        for window in [0, -5, TrafficWindow.maximumSeconds + 1] as [Int64] {
            do {
                _ = try await r.hub.geoSummary(
                    viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .country, limit: 10))
                XCTFail("window \(window) accepted")
            } catch { XCTAssertEqual(error as? ServiceError, .invalidConfiguration("Invalid geo summary query"), "\(window)") }
        }
        let nothing = try await r.hub.geoSummary(
            viewer: 501, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: nil, groupBy: .country, limit: 10))
        XCTAssertEqual(nothing.windowSeconds, 3_600, "without a window the map shows the last hour, as before")
    }

    // MARK: top lists from the long tiers

    private func bytes(_ r: Rig, _ dimension: TrafficDimension, window: Int64?) async throws -> [String: UInt64] {
        let ranks = try await r.hub.top(userID: 501, TrafficTopQuery(dimension: dimension, windowSeconds: window, limit: 100))
        return Dictionary(uniqueKeysWithValues: ranks.map { ($0.name, $0.totals.bytesIn) })
    }

    func testATopListReadsTheHourTheDayAndTheThirtyDayTiers() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sixtyDays = try await bytes(r, .host, window: 60 * d)
        XCTAssertEqual(sixtyDays, ["a.example": 6_000, "b.example": 3_000, "c.example": 5], "40 days ago is in the day tier")
        let twentyDays = try await bytes(r, .host, window: 20 * d)
        XCTAssertEqual(twentyDays, ["a.example": 4_000, "c.example": 5], "10 days ago is in the hour tier")
        let twoDays = try await bytes(r, .host, window: 2 * d)
        XCTAssertEqual(twoDays, ["c.example": 5])
        let fourHundredFifty = try await bytes(r, .host, window: 450 * d)
        XCTAssertEqual(fourHundredFifty["a.example"], 6_000, "500 days ago is older than the window, in the 30-day tier")
        let sixHundred = try await bytes(r, .host, window: 600 * d)
        XCTAssertEqual(sixHundred["a.example"], 7_000, "the 30-day tier answers a window that reaches it")
        let allTime = try await bytes(r, .process, window: nil)
        XCTAssertEqual(allTime, [curl: 7_000, safari: 3_005])
        let thousandYears = try await bytes(r, .process, window: TrafficWindow.maximumSeconds)
        XCTAssertEqual(thousandYears, allTime, "a window as long as the limit sees everything")
    }

    func testASeriesOverALongSpanReadsTheLongTiersAndConservesTheBytes() async throws {
        let r = try await rig()
        let to = Int64(now0.timeIntervalSince1970)
        let query = TrafficSeriesQuery(dimension: .all, from: to - 600 * 86_400, to: to, step: 30 * 86_400)
        let points = try await r.hub.series(userID: 501, query)
        XCTAssertEqual(points.reduce(0) { $0 + $1.totals.bytesIn }, 10_005, "every byte is in some point")
    }

    // MARK: the map from the destination table

    private func summary(_ r: Rig, window: Int64, _ change: (inout TrafficGeoSummaryQuery) -> Void = { _ in }) async throws -> TrafficGeoSummary {
        var query = TrafficGeoSummaryQuery(windowSeconds: window, groupBy: .location, limit: 100)
        change(&query)
        return try await r.hub.geoSummary(viewer: 501, includeOtherUsers: false, query)
    }

    func testAWindowLongerThanTheRowRetentionReadsTheDestinationTableByItsLastAddress() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sixty = try await summary(r, window: 60 * d)
        let keys = sixty.groups.map(\.key)
        XCTAssertEqual(keys, ["CH|Zurich|Zurich", "CH|Bern|Bern", "unknown"], "curl to a.example is in Zurich: its latest address, not the first or the second")
        let zurichGroup = try XCTUnwrap(sixty.groups.first)
        XCTAssertEqual(zurichGroup.connections, 3, "the pair's whole record: all three of its connections")
        XCTAssertEqual(zurichGroup.allowed, 3)
        XCTAssertEqual(zurichGroup.bytesIn, 7_000)
        XCTAssertEqual(zurichGroup.lastSeen, Int64(now0.timeIntervalSince1970) - 10 * d)
        XCTAssertEqual(zurichGroup.activeConnections, 0)
        XCTAssertEqual(sixty.groups[1].denied, 1)
        XCTAssertEqual(sixty.totalConnections, 5)
        XCTAssertEqual(sixty.windowSeconds, 60 * d)
        XCTAssertFalse(sixty.truncated)
        XCTAssertTrue(sixty.databaseAvailable)

        let twenty = try await summary(r, window: 20 * d)
        XCTAssertEqual(twenty.groups.map(\.key), ["CH|Zurich|Zurich", "unknown"], "pairs last seen within the window: b.example was seen 40 days ago")
        let country = try await summary(r, window: 60 * d) { $0.groupBy = .country }
        XCTAssertEqual(country.groups.map(\.key), ["CH", "unknown"])
        XCTAssertEqual(country.groups.first?.connections, 4)
        let thousand = try await summary(r, window: TrafficWindow.maximumSeconds)
        XCTAssertEqual(thousand.totalConnections, 5)
    }

    func testTheFiltersOfALongMapApplyToPairs() async throws {
        let r = try await rig()
        let d = Int64(day)
        let denied = try await summary(r, window: 60 * d) { $0.outcome = .denied }
        XCTAssertEqual(denied.groups.map(\.key), ["CH|Bern|Bern"])
        let allowed = try await summary(r, window: 60 * d) { $0.outcome = .allowed }
        XCTAssertEqual(allowed.groups.map(\.key), ["CH|Zurich|Zurich", "unknown"])
        let program = try await summary(r, window: 60 * d) { $0.process = safari }
        XCTAssertEqual(Set(program.groups.map(\.key)), ["CH|Bern|Bern", "unknown"])
        let none = try await summary(r, window: 60 * d) { $0.process = "/nowhere" }
        XCTAssertTrue(none.groups.isEmpty)
        let active = try await summary(r, window: 60 * d) { $0.activeOnly = true }
        XCTAssertTrue(active.groups.isEmpty, "only rows can be active; the one recent connection is closed")
    }

    func testAWindowWithinTheRowRetentionStillReadsTheRows() async throws {
        let r = try await rig()
        let d = Int64(day)
        let threeDays = try await summary(r, window: 3 * d)
        XCTAssertEqual(threeDays.groups.map(\.key), ["unknown"], "exactly the retention is still rows: only today's connection")
        XCTAssertEqual(threeDays.totalConnections, 1)
        let oneHour = try await summary(r, window: 3_600)
        XCTAssertEqual(oneHour.totalConnections, 1)
    }

    // MARK: the destination list

    private func destinations(_ r: Rig, others: Bool = false, _ change: (inout TrafficDestinationsQuery) -> Void = { _ in }) async throws
        -> [TrafficDestinationRow]
    {
        var query = TrafficDestinationsQuery()
        change(&query)
        return try await r.hub.destinations(viewer: 501, includeOtherUsers: others, query)
    }

    func testTheListCarriesTheCountersTheLastRuleAndAddressAndTheLocation() async throws {
        let r = try await rig()
        let rows = try await destinations(r)
        XCTAssertEqual(rows.map(\.host), ["c.example", "a.example", "b.example"], "newest first")
        let a = try XCTUnwrap(rows.first { $0.host == "a.example" })
        XCTAssertEqual(a.process, curl)
        XCTAssertEqual(a.connections, 3)
        XCTAssertEqual(a.allowed, 3)
        XCTAssertEqual(a.bytesIn, 7_000)
        XCTAssertEqual(a.firstSeen, Int64(now0.timeIntervalSince1970) - 500 * 86_400)
        XCTAssertEqual(a.lastSeen, Int64(now0.timeIntervalSince1970) - 10 * 86_400)
        XCTAssertEqual(a.remoteAddress, "198.51.100.2")
        XCTAssertEqual(a.location, zurich)
        XCTAssertEqual(a.userID, 501)
        XCTAssertEqual(rows.first { $0.host == "b.example" }?.denied, 1)
        XCTAssertEqual(rows.first { $0.host == "b.example" }?.location, bern)
        XCTAssertEqual(rows.first { $0.host == "c.example" }?.location, .unknown, "an address the database does not know")
    }

    func testTheListIsFilteredSortedPagedAndWindowed() async throws {
        let r = try await rig()
        let d = Int64(day)
        let sorted = try await destinations(r) { $0.sort = .totalBytesDescending }
        XCTAssertEqual(sorted.map(\.host), ["a.example", "b.example", "c.example"])
        let first = try await destinations(r) { $0.sort = .firstSeenAscending }
        XCTAssertEqual(first.map(\.host), ["a.example", "b.example", "c.example"])
        let paged = try await destinations(r) {
            $0.limit = 1
            $0.offset = 1
        }
        XCTAssertEqual(paged.map(\.host), ["a.example"])
        let twenty = try await destinations(r) { $0.windowSeconds = 20 * d }
        XCTAssertEqual(twenty.map(\.host), ["c.example", "a.example"], "last seen within the window")
        let program = try await destinations(r) { $0.process = safari }
        XCTAssertEqual(program.count, 2)
        let host = try await destinations(r) { $0.hostContains = "B.EX" }
        XCTAssertEqual(host.map(\.host), ["b.example"])
        let denied = try await destinations(r) { $0.outcome = .denied }
        XCTAssertEqual(denied.map(\.host), ["b.example"])
    }

    func testTheListSeparatesUsersAndShowsOthersOnlyWhenTheCallerIsAllowedTo() async throws {
        let r = try await rig()
        r.hub.decisionMade(decision("x", process: curl, host: "a.example", address: "198.51.100.1", user: 777, at: r.clock.now))
        await r.hub.drain()
        let own = try await destinations(r)
        XCTAssertEqual(own.count, 3)
        XCTAssertTrue(own.allSatisfy { $0.userID == 501 })
        let all = try await destinations(r, others: true)
        XCTAssertEqual(all.count, 4, "the other user's pair is a row of its own")
        XCTAssertEqual(all.filter { $0.userID == 777 }.map(\.host), ["a.example"])
        let other = try await r.hub.destinations(viewer: 888, includeOtherUsers: false, TrafficDestinationsQuery())
        XCTAssertTrue(other.isEmpty, "a user with no history")
    }

    func testBadDestinationQueriesAreRefused() async throws {
        let r = try await rig()
        let bad: [(String, (inout TrafficDestinationsQuery) -> Void)] = [
            ("limit 0", { $0.limit = 0 }), ("limit 1001", { $0.limit = 1_001 }), ("offset -1", { $0.offset = -1 }), ("offset", { $0.offset = 1_000_001 }),
            ("window 0", { $0.windowSeconds = 0 }), ("window", { $0.windowSeconds = TrafficWindow.maximumSeconds + 1 })
        ]
        for (name, change) in bad {
            do {
                _ = try await destinations(r, change)
                XCTFail("\(name) accepted")
            } catch { XCTAssertEqual(error as? ServiceError, .invalidConfiguration("Invalid destination query"), name) }
        }
        for outcome in [TrafficOutcome.unrecorded, .unknown("maybe")] {
            do {
                _ = try await destinations(r) { $0.outcome = outcome }
                XCTFail("\(outcome) accepted")
            } catch { XCTAssertEqual(error as? ServiceError, .invalidConfiguration("Unknown outcome filter")) }
        }
        let widest = try await destinations(r) { $0.windowSeconds = TrafficWindow.maximumSeconds }
        XCTAssertEqual(widest.count, 3)
    }
}
