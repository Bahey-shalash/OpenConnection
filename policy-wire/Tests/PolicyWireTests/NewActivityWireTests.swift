import Foundation
import PolicyWire
import SharedTestSupport
import Testing

/// The messages of the new-activity call: their goldens, the defaults and who may ask.
struct NewActivityWireTests {
    private let topic = "NewActivityWire"

    @Test("the request and the reply have goldens")
    func theRequestAndTheReplyHaveGoldens() throws {
        let query = TrafficNewActivityQuery(windowSeconds: 3_600, process: "/usr/bin/curl", sinceUpdate: true)
        try GoldenFile.expectCodable(query, topic, "TrafficNewActivityQuery.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
        let server = NewServerRow(
            name: "example.com", firstSeen: 1_800_000_100, hosts: 2, connections: 3, allowed: 2, denied: 1, bytesIn: 500, bytesOut: 40, newToUser: true)
        let row = ProgramActivityRow(
            process: "/usr/bin/curl", kind: .notable, firstSeen: 1_700_000_000, usualPerDay: 0.25, newServerCount: 1, newServers: [server],
            updates: [1_800_000_050])
        let reply = TrafficNewActivity(
            since: 1_800_000_000, until: 1_800_003_600, historyStart: 1_700_000_000, recording: true, programs: [row], programCount: 1)
        try GoldenFile.expectCodable(reply, topic, "TrafficNewActivity.json", encoder: WireCoding.encoder, decoder: WireCoding.decoder)
    }

    @Test("a request asks about the last day of the caller's own programs")
    func theDefaultsAndTheAuthority() {
        let query = TrafficNewActivityQuery()
        #expect(query.windowSeconds == 86_400)
        #expect(query.version == WireVersion.agent)
        #expect(AgentOperation.trafficNewActivity.authority == OperationAuthority(.boundConnection, origin: .access(.readHistory)))
    }
}
