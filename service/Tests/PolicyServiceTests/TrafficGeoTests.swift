import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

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

final class TrafficGeoTests: XCTestCase, @unchecked Sendable {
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

    /// BUG-SVC-04: the "Local Network" label follows the engine's built-in local-network set, so a "Local Network" rule matches every
    /// address the map labels local and none it does not.
    func testLocalAddressClassification() throws {
        let local = [
            "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.1.1", "224.0.0.251", "fe80::1", "fd12:3456::1", "ff01::1",
            "ff02::fb", "ff03::1", "ff05::2", "::ffff:192.168.1.1", "::ffff:10.0.0.1"
        ]
        // Shared address space (Tailscale), loopback, "this network", broadcast, wider multicast and fc00::/8 are not local to the engine.
        let remote = [
            "8.8.8.8", "172.15.0.1", "172.32.0.1", "100.64.0.1", "100.127.255.255", "100.63.255.255", "100.128.0.1", "192.169.0.1", "198.51.100.1",
            "127.0.0.1", "0.0.0.0", "255.255.255.255", "224.0.1.1", "239.255.255.250", "::1", "::", "fc00::1", "ff0e::1", "2001:db8::1",
            "2606:4700::1111", "::ffff:8.8.8.8", "fe00::1", "not an address", ""
        ]
        for address in local { XCTAssertTrue(LocalAddress.isLocal(address), address) }
        for address in remote { XCTAssertFalse(LocalAddress.isLocal(address), address) }
        // The same answer as a "Local Network" rule in the engine.
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "lan", action: .deny, destination: Destination(.localNetwork))]))
        for address in local + remote {
            let flow = Flow(
                id: address, process: ProcessIdentity(path: "/usr/bin/curl"), userID: 501, direction: .outgoing, transport: .udp, remoteAddress: address,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000))
            XCTAssertEqual(engine.evaluate(flow).ruleID == "lan", LocalAddress.isLocal(address), address)
        }
    }

    func testRowsCarryLocationsAndNothingWithoutADatabaseExceptLocalNetwork() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let rows = try await h.agentDecode([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        func location(_ address: String) -> TrafficLocation? { rows.first { $0.remoteAddress == address }?.location }
        XCTAssertEqual(location("198.51.100.1"), zurich)
        XCTAssertEqual(location("203.0.113.9"), tokyo)
        XCTAssertEqual(location("192.168.1.20"), .local)
        XCTAssertEqual(location("192.0.2.77"), .unknown)
        XCTAssertEqual(rows.count, 6, "other users' rows stay out")
        await h.shutdown()

        let bare = try await ServiceHarness.make()
        await seed(bare)
        let rows2 = try await bare.agentDecode([TrafficConnectionRow].self, bare.connectAgent()) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        XCTAssertEqual(rows2.first { $0.remoteAddress == "192.168.1.20" }?.location, .local)
        XCTAssertNil(rows2.first { $0.remoteAddress == "198.51.100.1" }?.location)
        await bare.shutdown()
    }

    func testSummaryPerPlaceAndPerCountry() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let agent = h.connectAgent()
        let byPlace = try await summary(h, agent)
        XCTAssertTrue(byPlace.databaseAvailable)
        XCTAssertEqual(byPlace.attribution, "IP Geolocation by DB-IP")
        XCTAssertEqual(byPlace.attributionURL, "https://db-ip.com")
        XCTAssertEqual(byPlace.totalConnections, 6)
        XCTAssertFalse(byPlace.truncated)
        XCTAssertEqual(byPlace.windowSeconds, 3600)
        let keys = byPlace.groups.map(\.key)
        XCTAssertEqual(keys, ["CH|Zurich|Zurich", "JP|Tokyo|Tokyo", "local", "CH|Bern|Bern", "unknown"], "ordered by bytes, then connections, then key")
        let zurichGroup = try XCTUnwrap(byPlace.groups.first { $0.key == "CH|Zurich|Zurich" })
        XCTAssertEqual(zurichGroup.connections, 2)
        XCTAssertEqual(zurichGroup.activeConnections, 1)
        XCTAssertEqual(zurichGroup.allowed, 2)
        XCTAssertEqual(zurichGroup.denied, 0)
        XCTAssertEqual(zurichGroup.bytesIn, 1_500)
        XCTAssertEqual(zurichGroup.bytesOut, 150)
        XCTAssertEqual(zurichGroup.location, zurich)
        let bernGroup = try XCTUnwrap(byPlace.groups.first { $0.key == "CH|Bern|Bern" })
        XCTAssertEqual(bernGroup.denied, 1)
        XCTAssertEqual(bernGroup.allowed, 0)
        XCTAssertEqual(byPlace.groups.first { $0.key == "JP|Tokyo|Tokyo" }?.bytesIn, 10, "the other user's 99999 bytes are not counted")
        XCTAssertEqual(byPlace.groups.first { $0.key == "local" }?.location, .local)
        XCTAssertEqual(byPlace.groups.first { $0.key == "unknown" }?.connections, 1)

        let byCountry = try await summary(h, agent) { $0.groupBy = .country }
        XCTAssertEqual(Set(byCountry.groups.map(\.key)), ["CH", "JP", "local", "unknown"])
        let ch = try XCTUnwrap(byCountry.groups.first { $0.key == "CH" })
        XCTAssertEqual(ch.connections, 3)
        XCTAssertEqual(ch.bytesIn, 1_500)
        XCTAssertEqual(ch.location, TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU"), "a country group carries no city or coordinates")

        // filters and limits
        let denied = try await summary(h, agent) { $0.outcome = .denied }
        XCTAssertEqual(denied.groups.map(\.key), ["CH|Bern|Bern"])
        let active = try await summary(h, agent) {
            $0.activeOnly = true
            $0.groupBy = .country
        }
        XCTAssertEqual(active.groups.first { $0.key == "CH" }?.connections, 2)
        let limited = try await summary(h, agent) { $0.limit = 2 }
        XCTAssertEqual(limited.groups.count, 2)
        XCTAssertEqual(limited.totalConnections, 6)
        for bad in [
            { (q: inout TrafficGeoSummaryQuery) in q.limit = 0 }, { $0.limit = 2001 }, { $0.windowSeconds = 0 },
            { $0.windowSeconds = TrafficWindow.maximumSeconds + 1 }
        ]
            as [(inout TrafficGeoSummaryQuery) -> Void]
        {
            do {
                _ = try await summary(h, agent, bad)
                XCTFail()
            } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Invalid geo summary query"), "\(error)") }
        }
        await h.shutdown()
    }

    func testWindowAndMissingDatabaseAndOtherUsers() async throws {
        let clock = MutableClock()
        let h = try await ServiceHarness.make(clock: clock.clock, geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        // the hub's own clock is real time; connections are recent, so a one-second window excludes nothing yet, a zero-length one is invalid
        await seed(h)
        let agent = h.connectAgent()
        let recent = try await summary(h, agent) { $0.windowSeconds = 60 }
        XCTAssertEqual(recent.totalConnections, 6)
        // other users' traffic: refused by default, shown to an administrator once the setting is off
        let own = try await summary(h, agent) {
            $0.includeOtherUsers = true
            $0.groupBy = .country
        }
        XCTAssertEqual(own.groups.first { $0.key == "JP" }?.bytesIn, 10)
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let all = try await summary(h, agent) {
            $0.includeOtherUsers = true
            $0.groupBy = .country
        }
        XCTAssertEqual(all.groups.first { $0.key == "JP" }?.bytesIn, 10 + 99_999)
        XCTAssertEqual(all.groups.first { $0.key == "JP" }?.connections, 2)
        await h.shutdown()

        let bare = try await ServiceHarness.make()
        await seed(bare)
        let none = try await summary(bare, bare.connectAgent())
        XCTAssertFalse(none.databaseAvailable)
        XCTAssertNil(none.attribution)
        XCTAssertEqual(none.groups.map(\.key), ["local"], "without a database only local-network traffic can be placed")
        await bare.shutdown()
    }

    func testHubSummaryDirectly() async throws {
        let h = try await ServiceHarness.make(geo: FakeGeo(places: geoPlaces))
        defer { Task { await h.shutdown() } }
        await seed(h)
        let result = try await h.hub.geoSummary(viewer: me, includeOtherUsers: false, TrafficGeoSummaryQuery(windowSeconds: nil, groupBy: .country, limit: 10))
        XCTAssertEqual(result.windowSeconds, 3600)
        XCTAssertEqual(result.groups.first?.key, "CH")
        await h.hub.setGeoProvider(nil)
        let provider = await h.hub.geoProvider
        XCTAssertNil(provider)
        await h.shutdown()
    }
}
