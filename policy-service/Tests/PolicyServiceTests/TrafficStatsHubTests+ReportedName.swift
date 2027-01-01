import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

extension TrafficStatsHubTests {
    @Test("a connection without a name of its own carries the name its program gave, apart from its host")
    func theReportedNameTravelsApart() async throws {
        let clock = MutableClock()
        let (hub, directory) = try hubFixture(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (id, names) in [("bare", nil), ("seen", ["www.example.com"])] {
            var flow = event(clock, id: id, user: 501, names: names).flow
            flow.assertedHostname = "claimed.example.org"
            hub.decisionMade(
                DecisionEvent(
                    flow: flow, decision: ServiceDecision(flowID: id, action: .allow, ruleID: nil, reason: "test", hideFromMonitor: false),
                    source: .policy, at: clock.now))
        }
        await hub.drain()
        let rows = try await hub.connections(userID: 501, TrafficConnectionsQuery())
        let bare = try #require(rows.first { $0.connectionID == "bare" })
        #expect(bare.reportedHost == "claimed.example.org" && bare.host != "claimed.example.org")
        #expect(rows.first { $0.connectionID == "seen" }?.reportedHost == nil)
    }
}
