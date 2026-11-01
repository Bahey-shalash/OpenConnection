import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import PolicyService

private struct FakeGeo: GeoLocationProviding {
    var places: [String: TrafficLocation]
    var attribution: String? { "IP Geolocation by DB-IP" }
    var attributionURL: String? { "https://db-ip.com" }
    func location(forAddress address: String) -> TrafficLocation? { places[address] }
}
private let zurich = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Zurich", latitude: 47.37, longitude: 8.54)
private let bern = TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Bern", city: "Bern", latitude: 46.95, longitude: 7.45)
private let tokyo = TrafficLocation(kind: .located, countryCode: "JP", continentCode: "AS", region: "Tokyo", city: "Tokyo", latitude: 35.69, longitude: 139.69)
private let geoPlaces = ["198.51.100.1": zurich, "198.51.100.2": zurich, "198.51.100.3": bern, "203.0.113.9": tokyo]

/// The traffic geo summary over real code-pinned anonymous XPC, with a scripted location database.
@Suite(.tags(.integration))
struct TrafficGeoIntegrationTests {
    private let me = geteuid()

    private func decision(_ id: String, user: UInt32? = nil, address: String, action: Action = .allow, at: Date) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: "/usr/bin/curl"), userID: user ?? me, direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "s"
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: action, ruleID: nil, reason: "t", hideFromMonitor: false), source: .policy, at: at)
    }

    /// Time is driven by the harness hub's own clock (real time here); connections are recent.
    private func seed(_ h: ServiceHarness) async {
        let now = Date()
        h.hub.decisionMade(decision("c1", address: "198.51.100.1", at: now))
        h.hub.recordTraffic(userID: me, flowID: "c1", bytesIn: 1_000, bytesOut: 100, closed: true)
        h.hub.decisionMade(decision("c2", address: "198.51.100.2", at: now))
        h.hub.recordTraffic(userID: me, flowID: "c2", bytesIn: 500, bytesOut: 50, closed: false)
        h.hub.decisionMade(decision("c3", address: "198.51.100.3", action: .deny, at: now))
        h.hub.decisionMade(decision("c4", address: "203.0.113.9", at: now))
        h.hub.recordTraffic(userID: me, flowID: "c4", bytesIn: 10, bytesOut: 5, closed: false)
        h.hub.decisionMade(decision("c5", address: "192.168.1.20", at: now))
        h.hub.recordTraffic(userID: me, flowID: "c5", bytesIn: 7, bytesOut: 7, closed: false)
        h.hub.decisionMade(decision("c6", address: "192.0.2.77", at: now))  // not in the database
        h.hub.decisionMade(decision("x1", user: me &+ 1, address: "203.0.113.9", at: now))
        h.hub.recordTraffic(userID: me &+ 1, flowID: "x1", bytesIn: 99_999, bytesOut: 0, closed: false)
        await h.hub.drain()
    }

    private func summary(_ h: ServiceHarness, _ connection: NSXPCConnection, _ change: (inout TrafficGeoSummaryQuery) -> Void = { _ in }) async throws
        -> TrafficGeoSummary
    {
        var query = TrafficGeoSummaryQuery()
        change(&query)
        let payload = try WireCoding.encoder.encode(query)
        return try await h.agentDecode(TrafficGeoSummary.self, connection) { proxy, done in proxy.trafficGeoSummary?(payload: payload, withReply: done) }
    }

    @Test("rows carry locations and nothing without a database except local network")
    func rowsCarryLocationsAndNothingWithoutADatabaseExceptLocalNetwork() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        func location(_ address: String) -> TrafficLocation? { rows.first { $0.remoteAddress == address }?.location }
        #expect(location("198.51.100.1") == zurich)
        #expect(location("203.0.113.9") == tokyo)
        #expect(location("192.168.1.20") == .local)
        #expect(location("192.0.2.77") == .unknown)
        #expect(rows.count == 6, "other users' rows stay out")
        await h.shutdown()

        let bare = try await ServiceHarness.make()
        await seed(bare)
        let rows2 = try await bare.agentDecode([TrafficConnectionRow].self, bare.connectAgent()) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        #expect(rows2.first { $0.remoteAddress == "192.168.1.20" }?.location == .local)
        #expect(rows2.first { $0.remoteAddress == "198.51.100.1" }?.location == nil)
        await bare.shutdown()
    }

    @Test("summary per place and per country")
    func summaryPerPlaceAndPerCountry() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let byPlace = try await summary(h, agent)
        #expect(byPlace.databaseAvailable)
        #expect(byPlace.attribution == "IP Geolocation by DB-IP")
        #expect(byPlace.attributionURL == "https://db-ip.com")
        #expect(byPlace.totalConnections == 6)
        #expect(!byPlace.truncated)
        #expect(byPlace.windowSeconds == 3600)
        let keys = byPlace.groups.map(\.key)
        #expect(keys == ["CH|Zurich|Zurich", "JP|Tokyo|Tokyo", "local", "CH|Bern|Bern", "unknown"], "ordered by bytes, then connections, then key")
        let zurichGroup = try #require(byPlace.groups.first { $0.key == "CH|Zurich|Zurich" })
        #expect(zurichGroup.connections == 2)
        #expect(zurichGroup.activeConnections == 1)
        #expect(zurichGroup.allowed == 2)
        #expect(zurichGroup.denied == 0)
        #expect(zurichGroup.bytesIn == 1_500)
        #expect(zurichGroup.bytesOut == 150)
        #expect(zurichGroup.location == zurich)
        let bernGroup = try #require(byPlace.groups.first { $0.key == "CH|Bern|Bern" })
        #expect(bernGroup.denied == 1)
        #expect(bernGroup.allowed == 0)
        #expect(byPlace.groups.first { $0.key == "JP|Tokyo|Tokyo" }?.bytesIn == 10, "the other user's 99999 bytes are not counted")
        #expect(byPlace.groups.first { $0.key == "local" }?.location == .local)
        #expect(byPlace.groups.first { $0.key == "unknown" }?.connections == 1)

        let byCountry = try await summary(h, agent) { $0.groupBy = .country }
        #expect(Set(byCountry.groups.map(\.key)) == ["CH", "JP", "local", "unknown"])
        let ch = try #require(byCountry.groups.first { $0.key == "CH" })
        #expect(ch.connections == 3)
        #expect(ch.bytesIn == 1_500)
        #expect(ch.location == TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU"), "a country group carries no city or coordinates")

        // filters and limits
        let denied = try await summary(h, agent) { $0.outcome = .denied }
        #expect(denied.groups.map(\.key) == ["CH|Bern|Bern"])
        let active = try await summary(h, agent) {
            $0.activeOnly = true
            $0.groupBy = .country
        }
        #expect(active.groups.first { $0.key == "CH" }?.connections == 2)
        let limited = try await summary(h, agent) { $0.limit = 2 }
        #expect(limited.groups.count == 2)
        #expect(limited.totalConnections == 6)
        for bad in [
            { (q: inout TrafficGeoSummaryQuery) in q.limit = 0 }, { $0.limit = 2001 }, { $0.windowSeconds = 0 },
            { $0.windowSeconds = TrafficWindow.maximumSeconds + 1 }
        ]
            as [(inout TrafficGeoSummaryQuery) -> Void]
        {
            await #expect(throws: ServiceReplyError.invalid("Invalid geo summary query")) {
                _ = try await summary(h, agent, bad)
            }
        }
        await h.shutdown()
    }

    @Test("window and missing database and other users")
    func windowAndMissingDatabaseAndOtherUsers() async throws {
        let clock = MutableClock()
        let h = try await ServiceHarness.make(clock: clock.clock, geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        // the hub's own clock is real time; connections are recent, so a one-second window excludes nothing yet, a zero-length one is invalid
        await seed(h)
        let agent = h.connectAgent()
        let recent = try await summary(h, agent) { $0.windowSeconds = 60 }
        #expect(recent.totalConnections == 6)
        // other users' traffic: refused by default, shown to an administrator once the setting is off
        let own = try await summary(h, agent) {
            $0.includeOtherUsers = true
            $0.groupBy = .country
        }
        #expect(own.groups.first { $0.key == "JP" }?.bytesIn == 10)
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let all = try await summary(h, agent) {
            $0.includeOtherUsers = true
            $0.groupBy = .country
        }
        #expect(all.groups.first { $0.key == "JP" }?.bytesIn == UInt64(10 + 99_999))
        #expect(all.groups.first { $0.key == "JP" }?.connections == 2)
        await h.shutdown()

        let bare = try await ServiceHarness.make()
        await seed(bare)
        let none = try await summary(bare, bare.connectAgent())
        #expect(!none.databaseAvailable)
        #expect(none.attribution == nil)
        #expect(none.groups.map(\.key) == ["local"], "without a database only local-network traffic can be placed")
        await bare.shutdown()
    }

    @Test("the hub summarises places and countries directly")
    func hubSummaryDirectly() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let result = try await h.hub.geoSummary(viewer: me, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: nil, groupBy: .country, limit: 10))
        #expect(result.windowSeconds == 3600)
        #expect(result.groups.first?.key == "CH")
        await h.hub.setGeoProvider(nil)
        let provider = await h.hub.geoProvider
        #expect(provider == nil)
        await h.shutdown()
    }
}
