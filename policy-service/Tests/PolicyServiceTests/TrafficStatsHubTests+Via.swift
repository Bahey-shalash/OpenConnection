import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

extension TrafficStatsHubTests {
    func viaHub(_ clock: MutableClock, directory: URL) throws -> TrafficStatsHub {
        try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false, clock: clock.clock)
    }

    func viaEvent(_ clock: MutableClock, id: String, user: UInt32 = 501, helper: String?) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: app), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 22,
            verifiedHostnames: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "s"
        flow.helper = helper.map { ProcessIdentity(path: $0) }
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: "r1", reason: "test", hideFromMonitor: false), source: .policy,
            at: clock.now)
    }

    @Test("connection rows carry the helper and counters stay on the app")
    func connectionRowsCarryTheHelperAndCountersStayOnTheApp() async throws {
        let clock = MutableClock()
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try viaHub(clock, directory: directory)
        hub.decisionMade(viaEvent(clock, id: "viaHelper", helper: ssh))
        hub.decisionMade(viaEvent(clock, id: "direct", helper: nil))
        hub.decisionMade(viaEvent(clock, id: "sameAsApp", helper: app))  // a helper equal to the app is no helper
        hub.recordTraffic(userID: 501, flowID: "viaHelper", bytesIn: 30, bytesOut: 3, closed: false)
        await hub.drain()
        let rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        let via = Dictionary(uniqueKeysWithValues: rows.map { ($0.connectionID, $0.via) })
        #expect(via["viaHelper"] == .some(ssh))
        #expect(via["direct"] == .some(nil))
        #expect(via["sameAsApp"] == .some(nil))
        #expect(rows.first { $0.connectionID == "viaHelper" }?.process == app)
        let top = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process))
        #expect(top.map(\.name) == [app], "the helper is not a counter key")
        // The administrator view carries it as well.
        let all = try await hub.connections(viewer: 502, includeOtherUsers: true, TrafficConnectionsQuery())
        #expect(all.first { $0.connectionID == "viaHelper" }?.via == ssh)
    }

    @Test("a query finds connections by a part of the helper and by their direction")
    func aQueryFindsTheHelperAndTheDirection() async throws {
        let clock = MutableClock()
        let hub = try viaHub(clock, directory: try scratch.privateDirectory())
        hub.decisionMade(viaEvent(clock, id: "viaHelper", helper: ssh))
        hub.decisionMade(viaEvent(clock, id: "direct", helper: nil))
        await hub.drain()
        var query = TrafficConnectionsQuery()
        query.text = (ssh as NSString).lastPathComponent.uppercased()
        #expect(try await hub.connections(userID: 501, query).map(\.connectionID) == ["viaHelper"])
        query.text = nil
        query.direction = .outgoing
        #expect(try await hub.connections(userID: 501, query).count == 2)
        query.direction = .incoming
        #expect(try await hub.connections(userID: 501, query).isEmpty)
    }

    @Test("via survives restart")
    func viaSurvivesRestart() async throws {
        let clock = MutableClock()
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let h = try viaHub(clock, directory: directory)
            h.decisionMade(viaEvent(clock, id: "c", helper: ssh))
            await h.drain()
        }
        let reopened = try viaHub(clock, directory: directory)
        let rows = try await reopened.connections(userID: 501, TrafficConnectionsQuery())
        #expect(rows.first?.via == ssh)
    }
}
