import XCTest
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionKit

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
        XCTAssertEqual(source.lastGeoQuery?.windowSeconds, 30 * 86_400, "All is the service's limit")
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
        let m = MonitorModel()
        m.trafficSource = traffic
        m.geo.source = traffic
        m.clock = { Self.now }
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        m.geo.visible = true
        await m.refresh()
        XCTAssertEqual(m.records.count, 3)
        XCTAssertEqual(m.connections.first { $0.id == "a" }?.location?.city, "Berlin")
        XCTAssertEqual(GeoMapModel.caption(for: m.connections.first { $0.id == "a" }?.location), m.geo.markers.first { $0.id == "DE||Berlin" }?.title)
        XCTAssertNil(GeoMapModel.caption(for: m.connections.first { $0.id == "c" }?.location))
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

// MARK: DNS dashboard and log

final class FakeDNS: DNSSource, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [DNSLogEntry] = []
    private var handler: (@Sendable (DNSPush) -> Void)?
    var subscribeCount = 0, unsubscribeCount = 0
    var filters: [DNSLogFilter] = []
    var subscriptions: [DNSSubscription] = []
    var failure: (any Error)?
    var snapshot: DNSMetricsSnapshot
    init() throws { snapshot = try Self.snapshot(queries: 10) }

    static func entry(_ n: UInt64, outcome: String = "answered", name: String? = nil, process: String? = "/usr/bin/curl", user: UInt32 = 501) throws
        -> DNSLogEntry
    {
        var json: [String: Any] = [
            "sequence": n, "time": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(n))),
            "name": name ?? "host\(n).example.com", "queryType": "A", "outcome": outcome,
            "resolverRole": "primary", "resolver": "dns.example.org", "dnsProtocol": "https", "channel": "udp", "route": "base", "usedSecondary": false,
            "userID": user
        ]
        if let process { json["process"] = process }
        return try FakeBackend.decode(json)
    }
    static func snapshot(queries: Int, stale: Bool = false) throws -> DNSMetricsSnapshot {
        let now = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000))
        func resolver(_ proto: String, done: Int, ok: Int, avg: Double) -> [String: Any] {
            [
                "creationDate": now, "dnsProtocol": proto, "serverName": "dns.example.org", "completionCount": done, "successCount": ok,
                "failureCount": done - ok, "secondaryUsageCount": 0, "consecutiveOutcomeCount": 0, "averageResponseTime": avg, "maximumResponseTime": avg * 3,
                "runningCount": 0, "abortionCount": 0
            ]
        }
        var secondary = resolver("tls", done: 4, ok: 3, avg: 0.05)
        secondary["secondaryUsageCount"] = 4
        let summary: [String: Any] = [
            "creationDate": now, "windowSeconds": 120, "queryCount": queries, "answeredCount": queries - 1, "failureCount": 1, "formatErrorCount": 0,
            "refusedCount": 0, "notImplementedCount": 0, "droppedCount": 0, "truncatedCount": 0, "abortionCount": 0, "runningCount": 0,
            "averageResponseTime": 0.02, "exceptionRouteCount": 2, "profileRouteCount": 0, "baseRouteCount": queries - 2,
            "queriesByProtocol": ["https": queries - 4, "tls": 4]
        ]
        return try FakeBackend.decode([
            "report": [
                "summaryMetrics": summary, "primaryResolverMetrics": resolver("https", done: 6, ok: 6, avg: 0.02), "secondaryResolverMetrics": secondary
            ], "receivedAt": now, "stale": stale, "loggingActive": true
        ])
    }
    static func push(_ seq: UInt64, entries: [DNSLogEntry], previous: UInt64, metrics: DNSMetricsSnapshot? = nil) throws -> DNSPush {
        var json: [String: Any] = [
            "sequence": seq, "entries": try JSONSerialization.jsonObject(with: ConfigurationWire.encoder.encode(entries)), "previousLogSequence": previous,
            "lastLogSequence": entries.last?.sequence ?? previous
        ]
        if let metrics { json["metrics"] = try JSONSerialization.jsonObject(with: ConfigurationWire.encoder.encode(metrics)) }
        return try FakeBackend.decode(json)
    }
    func set(_ e: [DNSLogEntry]) { lock.withLock { entries = e } }
    func deliver(_ push: DNSPush) { lock.withLock { handler }?(push) }
    var hasHandler: Bool { lock.withLock { handler != nil } }

    func metrics() async throws -> DNSMetricsSnapshot { snapshot }
    func log(filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult {
        let (list, f): ([DNSLogEntry], (any Error)?) = lock.withLock {
            filters.append(filter)
            return (entries, failure)
        }
        if let f { throw f }
        let picked = Array(list.filter { $0.sequence > (filter.afterSequence ?? 0) }.suffix(limit))
        return try FakeBackend.decode([
            "entries": try JSONSerialization.jsonObject(with: ConfigurationWire.encoder.encode(picked)), "lastSequence": list.last?.sequence ?? 0, "missed": 0,
            "loggingActive": true, "capacity": 2000
        ])
    }
    func subscribe(_ s: DNSSubscription) async throws -> DNSSubscriptionReply {
        let (last, f): (UInt64, (any Error)?) = lock.withLock {
            subscribeCount += 1
            subscriptions.append(s)
            return (entries.last?.sequence ?? 0, failure)
        }
        if let f { throw f }
        return try FakeBackend.decode([
            "metrics": try JSONSerialization.jsonObject(with: ConfigurationWire.encoder.encode(snapshot)), "lastLogSequence": last, "capacity": 2000
        ])
    }
    func unsubscribe() async throws { lock.withLock { unsubscribeCount += 1 } }
    func setUpdateHandler(_ h: (@Sendable (DNSPush) -> Void)?) { lock.withLock { handler = h } }
}

@MainActor final class DNSDashboardTests: XCTestCase {
    func make(_ entries: [DNSLogEntry] = []) throws -> (DNSDashboardModel, FakeDNS) {
        let fake = try FakeDNS()
        fake.set(entries)
        let m = DNSDashboardModel()
        m.source = fake
        return (m, fake)
    }
    func testStartSubscribesFillsTheLogAndBuildsTheCards() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1), try FakeDNS.entry(2)])
        await m.acquire()
        XCTAssertTrue(m.subscribed)
        XCTAssertTrue(fake.hasHandler)
        XCTAssertEqual(m.entries.map(\.sequence), [1, 2])
        XCTAssertEqual(m.lastSequence, 2)
        XCTAssertEqual(m.summary?.queryCount, 10)
        XCTAssertEqual(m.cards.map(\.kind), [.primary, .secondary])
        XCTAssertEqual(m.cards[0].averageMilliseconds ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(m.cards[1].failovers, 4)
        XCTAssertEqual(m.failovers, 4)
        XCTAssertEqual(m.cards[1].successRate ?? 0, 0.75, accuracy: 0.001)
        XCTAssertEqual(m.queriesByProtocol.map(\.name), ["https", "tls"])
        XCTAssertEqual(m.routes.map(\.count), [2, 8])
    }
    func testOtherUsersAreAskedForOnlyWhenTheMonitorScopeIsAll() async throws {
        let (m, fake) = try make()
        await m.acquire()
        XCTAssertNil(fake.subscriptions.last?.includeOtherUsers)
        XCTAssertNil(fake.filters.last?.includeOtherUsers)
        await m.release()
        m.includeOtherUsers = { true }
        await m.acquire()
        XCTAssertEqual(fake.subscriptions.last?.includeOtherUsers, true)
        XCTAssertEqual(fake.filters.last?.includeOtherUsers, true)
    }
    func testPushedEntriesAndMetricsAreAppended() async throws {
        let (m, _) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        m.handle(
            try FakeDNS.push(
                1, entries: [try FakeDNS.entry(2), try FakeDNS.entry(3, outcome: "timeout")], previous: 1, metrics: try FakeDNS.snapshot(queries: 20)))
        XCTAssertEqual(m.entries.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(m.summary?.queryCount, 20)
        XCTAssertEqual(m.samples.count, 1)
        m.handle(try FakeDNS.push(2, entries: [try FakeDNS.entry(3, outcome: "timeout")], previous: 2))
        XCTAssertEqual(m.entries.count, 3, "an entry already shown is not added twice")
    }
    func testAGapInTheSequenceCatchesUpFromTheService() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3), try FakeDNS.entry(4)])
        m.handle(try FakeDNS.push(5, entries: [try FakeDNS.entry(4)], previous: 3))  // 2 and 3 were lost
        for _ in 0..<50 where m.entries.count < 4 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(m.entries.map(\.sequence), [1, 2, 3, 4])
        XCTAssertEqual(fake.filters.last?.afterSequence, 1)
    }
    func testPauseFreezesTheListAndResumeReadsWhatWasMissed() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        await m.setPaused(true)
        m.handle(try FakeDNS.push(1, entries: [try FakeDNS.entry(2)], previous: 1))
        XCTAssertEqual(m.entries.map(\.sequence), [1], "paused: nothing changes")
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3)])
        await m.setPaused(false)
        XCTAssertEqual(m.entries.map(\.sequence), [1, 2, 3])
    }
    func testClearHidesEarlierEntriesButNewOnesStillArrive() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1), try FakeDNS.entry(2)])
        await m.acquire()
        m.clear()
        XCTAssertTrue(m.entries.isEmpty)
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3)])
        await m.catchUp()
        XCTAssertEqual(m.entries.map(\.sequence), [3])
    }
    func testFiltersMatchTextErrorsAndProcess() async throws {
        let (m, _) = try make([
            try FakeDNS.entry(1, name: "tracker.example.net"), try FakeDNS.entry(2, outcome: "timeout", name: "slow.example.org"),
            try FakeDNS.entry(3, name: "www.example.org", process: "/Applications/Browser.app/Contents/MacOS/Browser")
        ])
        await m.acquire()
        m.errorsOnly = true
        XCTAssertEqual(m.visibleEntries.map(\.sequence), [2])
        m.errorsOnly = false
        m.filterText = "tracker"
        XCTAssertEqual(m.visibleEntries.map(\.sequence), [1])
        m.filterText = "browser"
        XCTAssertEqual(m.visibleEntries.map(\.sequence), [3])
        m.filterText = "TIMEOUT"
        XCTAssertEqual(m.visibleEntries.map(\.sequence), [2])
        m.filterText = ""
        XCTAssertEqual(m.visibleEntries.count, 3)
    }
    func testTheSubscriptionLivesWhileAnyWindowIsOpen() async throws {
        let (m, fake) = try make()
        await m.acquire()
        await m.acquire()
        XCTAssertEqual(fake.subscribeCount, 1)
        await m.release()
        XCTAssertEqual(fake.unsubscribeCount, 0)
        XCTAssertTrue(m.subscribed)
        await m.release()
        XCTAssertEqual(fake.unsubscribeCount, 1)
        XCTAssertFalse(m.subscribed)
        XCTAssertFalse(fake.hasHandler)
    }
    func testAnOldServiceOrAMissingSourceIsReported() async throws {
        let (m, fake) = try make()
        fake.failure = StoreError.invalid("unavailable")
        await m.acquire()
        XCTAssertFalse(m.subscribed)
        XCTAssertTrue(m.status.contains("could not be read"))
        let none = DNSDashboardModel()
        await none.acquire()
        XCTAssertFalse(none.subscribed)
    }
    func testSamplesAreBoundedAndStaleIsReported() async throws {
        let (m, _) = try make()
        for i in 0..<(DNSDashboardModel.sampleLimit + 10) {
            var s = try FakeDNS.snapshot(queries: 5)
            s.receivedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(i))
            m.apply(s)
        }
        XCTAssertEqual(m.samples.count, DNSDashboardModel.sampleLimit)
        m.apply(try FakeDNS.snapshot(queries: 5, stale: true))
        XCTAssertTrue(m.stale)
    }
    func testTheLogIsBounded() async throws {
        let (m, fake) = try make((1...UInt64(DNSDashboardModel.entryLimit + 50)).map { try! FakeDNS.entry($0) })
        _ = fake
        await m.acquire()
        XCTAssertLessThanOrEqual(m.entries.count, DNSDashboardModel.entryLimit)
        XCTAssertEqual(m.entries.last?.sequence, UInt64(DNSDashboardModel.entryLimit + 50))
    }
    func testTheDemoSourceWorksThroughTheModel() async throws {
        let m = DNSDashboardModel()
        m.source = DemoDNSSource()
        await m.acquire()
        XCTAssertFalse(m.entries.isEmpty)
        XCTAssertEqual(m.cards.count, 3)
        await m.release()
    }
}
