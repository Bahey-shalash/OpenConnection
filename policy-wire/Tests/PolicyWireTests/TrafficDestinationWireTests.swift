import Testing
import Foundation
import PolicyCore
import PolicyWireTestSupport
import SharedTestSupport
import PolicyWire

/// The destination list and the history erase (history-store-design.md, section 5): their goldens, which are new files, the version
/// of their requests, the longest query window and what the authorization table says about the two calls.
struct TrafficDestinationWireTests {
    private typealias F = WireGoldenFixtures
    private let topic = "TrafficDestinationWire"

    @discardableResult
    private func expectGolden<T: Codable>(_ value: T, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> String
    {
        try GoldenFile.expectCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, filePath: filePath, sourceLocation: sourceLocation)
    }

    @Test("the destination query and rows have goldens")
    func theDestinationQueryAndRowsHaveGoldens() throws {
        var query = TrafficDestinationsQuery(sort: .connectionsDescending, limit: 50, offset: 10)
        query.windowSeconds = 31_536_000
        query.process = "/usr/bin/curl"
        query.hostContains = "example"
        query.outcome = .denied
        query.includeOtherUsers = true
        try expectGolden(query, "TrafficDestinationsQuery")
        let row = TrafficDestinationRow(
            process: "/Applications/Example.app", host: "example.com", firstSeen: 1_800_000_000, lastSeen: 1_800_086_400, connections: 12, allowed: 10,
            denied: 2, bytesIn: 100, bytesOut: 200, ruleID: "rule-1", remoteAddress: "203.0.113.9", userID: 501, location: F.location)
        let bare = TrafficDestinationRow(
            process: "/usr/bin/curl", host: "other.example", firstSeen: 1_800_000_000, lastSeen: 1_800_000_000, connections: 1, allowed: 0, denied: 1,
            bytesIn: 0, bytesOut: 0)
        let text = try expectGolden([row, bare], "TrafficDestinationRowList")
        #expect(!text.contains(#""ruleID":null"#), "an absent field is left out, as in the connection rows")
    }

    @Test("the erase request and result have goldens")
    func theEraseRequestAndResultHaveGoldens() throws {
        try expectGolden(EraseHistoryRequest(includeRuleUsage: true), "EraseHistoryRequest")
        try expectGolden(EraseHistoryResult(connections: 1_415, destinations: 320, ruleUsage: 0, generation: 42), "EraseHistoryResult")
        let bare = try WireCoding.encoder.encode(EraseHistoryRequest())
        #expect(String(decoding: bare, as: UTF8.self) == #"{"version":2}"#, "the rule usage stays unless asked for")
    }

    @Test("the destination query has its documented defaults")
    func theDefaultsOfTheDestinationQuery() throws {
        let query = TrafficDestinationsQuery()
        #expect(query.sort == .lastSeenDescending)
        #expect(query.limit == 200)
        #expect(query.offset == 0)
        #expect(query.windowSeconds == nil, "all time")
        #expect(query.version == WireVersion.agent)
    }

    /// A request written without the `version` key decodes as the initial version, as every request of the agent family does.
    @Test("a request without its version decodes as the initial version")
    func bothRequestsDecodeWithoutTheirVersion() throws {
        let query = try WireCoding.decoder.decode(TrafficDestinationsQuery.self, from: Data(#"{"limit":5,"offset":0,"sort":"firstSeenAscending"}"#.utf8))
        #expect(query.version == WireVersion.initial)
        #expect(query.sort == .firstSeenAscending)
        let erase = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: Data("{}".utf8))
        #expect(erase.version == WireVersion.initial)
        #expect(erase.includeRuleUsage == nil)
        let current = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: WireCoding.encoder.encode(EraseHistoryRequest()))
        #expect(current.version == WireVersion.agent)
    }

    @Test("the longest window is a thousand years")
    func theLongestWindowIsAThousandYears() {
        #expect(TrafficWindow.maximumSeconds == 31_536_000_000)
    }

    @Test("the table authorizes the list like the connections and the erase for writers only")
    func theTableAuthorizesTheListLikeTheConnectionsAndTheEraseForWritersOnly() {
        #expect(AgentOperation.trafficDestinations.authority == AgentOperation.trafficConnections.authority)
        #expect(AgentOperation.trafficDestinations.authority == OperationAuthority(.boundConnection, origin: .access(.readHistory)))
        #expect(AgentOperation.eraseHistory.authority == OperationAuthority(.writer, origin: .access(.changeSettings)))
    }
}
