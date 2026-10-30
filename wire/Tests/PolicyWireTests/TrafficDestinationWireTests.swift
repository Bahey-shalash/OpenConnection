import XCTest
import Foundation
import PolicyCore
import PolicyWireTestSupport
import PolicyWire

/// The destination list and the history erase (history-store-design.md, section 5): their goldens, which are new files, the version
/// of their requests, the longest query window and what the authorization table says about the two calls.
final class TrafficDestinationWireTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "TrafficDestinationWire"

    @discardableResult
    private func assertGolden<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, file: file, line: line)
    }

    func testTheDestinationQueryAndRowsHaveGoldens() throws {
        var query = TrafficDestinationsQuery(sort: .connectionsDescending, limit: 50, offset: 10)
        query.windowSeconds = 31_536_000
        query.process = "/usr/bin/curl"
        query.hostContains = "example"
        query.outcome = .denied
        query.includeOtherUsers = true
        try assertGolden(query, "TrafficDestinationsQuery")
        let row = TrafficDestinationRow(
            process: "/Applications/Example.app", host: "example.com", firstSeen: 1_800_000_000, lastSeen: 1_800_086_400, connections: 12, allowed: 10,
            denied: 2, bytesIn: 100, bytesOut: 200, ruleID: "rule-1", remoteAddress: "203.0.113.9", userID: 501, location: F.location)
        let bare = TrafficDestinationRow(
            process: "/usr/bin/curl", host: "other.example", firstSeen: 1_800_000_000, lastSeen: 1_800_000_000, connections: 1, allowed: 0, denied: 1,
            bytesIn: 0, bytesOut: 0)
        let text = try assertGolden([row, bare], "TrafficDestinationRowList")
        XCTAssertFalse(text.contains(#""ruleID":null"#), "an absent field is left out, as in the connection rows")
    }

    func testTheEraseRequestAndResultHaveGoldens() throws {
        try assertGolden(EraseHistoryRequest(includeRuleUsage: true), "EraseHistoryRequest")
        try assertGolden(EraseHistoryResult(connections: 1_415, destinations: 320, ruleUsage: 0, generation: 42), "EraseHistoryResult")
        let bare = try WireCoding.encoder.encode(EraseHistoryRequest())
        XCTAssertEqual(String(decoding: bare, as: UTF8.self), #"{"version":2}"#, "the rule usage stays unless asked for")
    }

    func testTheDefaultsOfTheDestinationQuery() throws {
        let query = TrafficDestinationsQuery()
        XCTAssertEqual(query.sort, .lastSeenDescending)
        XCTAssertEqual(query.limit, 200)
        XCTAssertEqual(query.offset, 0)
        XCTAssertNil(query.windowSeconds, "all time")
        XCTAssertEqual(query.version, WireVersion.agent)
    }

    /// A request written without the `version` key decodes as the initial version, as every request of the agent family does.
    func testBothRequestsDecodeWithoutTheirVersion() throws {
        let query = try WireCoding.decoder.decode(TrafficDestinationsQuery.self, from: Data(#"{"limit":5,"offset":0,"sort":"firstSeenAscending"}"#.utf8))
        XCTAssertEqual(query.version, WireVersion.initial)
        XCTAssertEqual(query.sort, .firstSeenAscending)
        let erase = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: Data("{}".utf8))
        XCTAssertEqual(erase.version, WireVersion.initial)
        XCTAssertNil(erase.includeRuleUsage)
        let current = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: WireCoding.encoder.encode(EraseHistoryRequest()))
        XCTAssertEqual(current.version, WireVersion.agent)
    }

    func testTheLongestWindowIsAThousandYears() {
        XCTAssertEqual(TrafficWindow.maximumSeconds, 31_536_000_000)
    }

    func testTheTableAuthorizesTheListLikeTheConnectionsAndTheEraseForWritersOnly() {
        XCTAssertEqual(AgentOperation.trafficDestinations.authority, AgentOperation.trafficConnections.authority)
        XCTAssertEqual(AgentOperation.trafficDestinations.authority, OperationAuthority(.boundConnection))
        XCTAssertEqual(AgentOperation.eraseHistory.authority, OperationAuthority(.writer, origin: .always))
    }
}
