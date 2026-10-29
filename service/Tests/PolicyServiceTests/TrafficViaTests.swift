import XCTest
import Foundation
import CryptoKit
import PolicyCore
import TrafficStats
@testable import PolicyService
import PolicyWire

/// "App via helper": the responsible app stays the counter key, the helper that opened the socket rides along as `via`.
final class TrafficViaTests: XCTestCase, @unchecked Sendable {
    private let app = "/Applications/VSCodium.app/Contents/MacOS/Electron", ssh = "/usr/bin/ssh"

    private func hub(_ clock: MutableClock, directory: URL) throws -> TrafficStatsHub {
        try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false, clock: clock.clock)
    }
    private func event(_ clock: MutableClock, id: String, user: UInt32 = 501, helper: String?) -> DecisionEvent {
        var flow = Flow(
            id: id, process: ProcessIdentity(path: app), userID: user, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 22,
            verifiedHostnames: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "s"
        flow.helper = helper.map { ProcessIdentity(path: $0) }
        return DecisionEvent(
            flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: "r1", reason: "test", hideFromMonitor: false), source: .policy,
            at: clock.now)
    }

    func testConnectionRowsCarryTheHelperAndCountersStayOnTheApp() async throws {
        let clock = MutableClock()
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try hub(clock, directory: directory)
        hub.decisionMade(event(clock, id: "viaHelper", helper: ssh))
        hub.decisionMade(event(clock, id: "direct", helper: nil))
        hub.decisionMade(event(clock, id: "sameAsApp", helper: app))  // a helper equal to the app is no helper
        hub.recordTraffic(userID: 501, flowID: "viaHelper", bytesIn: 30, bytesOut: 3, closed: false)
        await hub.drain()
        let rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        let via = Dictionary(uniqueKeysWithValues: rows.map { ($0.connectionID, $0.via) })
        XCTAssertEqual(via["viaHelper"], .some(ssh))
        XCTAssertEqual(via["direct"], .some(nil))
        XCTAssertEqual(via["sameAsApp"], .some(nil))
        XCTAssertEqual(rows.first { $0.connectionID == "viaHelper" }?.process, app)
        let top = try await hub.top(userID: 501, TrafficTopQuery(dimension: .process))
        XCTAssertEqual(top.map(\.name), [app], "the helper is not a counter key")
        // The administrator view carries it as well.
        let all = try await hub.connections(viewer: 502, includeOtherUsers: true, TrafficConnectionsQuery())
        XCTAssertEqual(all.first { $0.connectionID == "viaHelper" }?.via, ssh)
    }

    func testViaSurvivesRestart() async throws {
        let clock = MutableClock()
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let h = try hub(clock, directory: directory)
            h.decisionMade(event(clock, id: "c", helper: ssh))
            await h.drain()
        }
        let reopened = try hub(clock, directory: directory)
        let rows = try await reopened.connections(userID: 501, TrafficConnectionsQuery())
        XCTAssertEqual(rows.first?.via, ssh)
    }

    func testRowWireFormatIsCompatibleInBothDirections() throws {
        var row = TrafficConnectionRow(
            connectionID: "c", process: app, host: nil, domain: nil, remoteAddress: nil, remotePort: 22, ruleID: nil, outcome: .allowed,
            firstSeen: 1, lastSeen: 2, closedAt: nil, bytesIn: 0, bytesOut: 0)
        XCTAssertNil(row.via)
        let direct = try WireCoding.encoder.encode(row)
        XCTAssertFalse(String(decoding: direct, as: UTF8.self).contains("via"), "absent when there is no helper, so old peers see the old shape")
        row.via = ssh
        XCTAssertEqual(try WireCoding.decoder.decode(TrafficConnectionRow.self, from: WireCoding.encoder.encode(row)), row)
        // A row from an older service has no `via` key.
        XCTAssertNil(try WireCoding.decoder.decode(TrafficConnectionRow.self, from: direct).via)
    }
}
