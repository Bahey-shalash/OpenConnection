import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// The Apps page: which apps it lists, in which order, and what its buttons change.
@MainActor struct AppsScreenModelTests {
    private func graph(_ records: [DestinationRecord]) -> AppGraph {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.controls.operationMode = .interactive
        graph.appsScreen.readSignature = { _ in nil }
        graph.destinations.merge(
            records.enumerated().map { i, r in
                var c = MonitorConnection(
                    id: "c\(i)", processPath: r.processPath, host: r.destination, remoteAddress: "203.0.113.4", firstSeen: r.firstSeen)
                c.lastSeen = r.lastSeen
                return c
            })
        return graph
    }
    private func record(_ host: String, _ path: String, first: TimeInterval, last: TimeInterval, bytes: UInt64 = 0) -> DestinationRecord {
        let now = ManualClock().now()
        var r = DestinationRecord(
            key: DestinationRecord.key(process: path, destination: host), processPath: path, destination: host, firstSeen: now.addingTimeInterval(-first),
            lastSeen: now.addingTimeInterval(-last))
        r.bytesSent = bytes
        return r
    }

    @Test("an app is listed once with its places, the last active one first")
    func appIsListedOnceWithItsPlaces() throws {
        let entries = AppEntry.entries(of: [
            record("a.example.com", "/bin/one", first: 900, last: 800, bytes: 5), record("b.example.com", "/bin/two", first: 500, last: 400),
            record("c.example.com", "/bin/one", first: 700, last: 10, bytes: 6)
        ])
        #expect(entries.map(\.name) == ["one", "two"])
        let one = try #require(entries.first)
        #expect(one.places.map(\.destination) == ["c.example.com", "a.example.com"])
        #expect(one.bytes == 11)
        #expect(one.lastSeen.timeIntervalSince(one.firstSeen) == 890)
    }

    @Test("the search finds an app by its name and by a place it talks to")
    func searchFindsAnAppByNameAndPlace() {
        let entries = AppEntry.entries(of: [
            record("a.example.com", "/bin/one", first: 9, last: 8), record("b.example.net", "/bin/two", first: 9, last: 7)
        ])
        let screen = graph([]).appsScreen
        #expect(screen.visible(entries, filter: .all, search: " ONE ").map(\.name) == ["one"])
        #expect(screen.visible(entries, filter: .all, search: "example.net").map(\.name) == ["two"])
        #expect(screen.visible(entries, filter: .all, search: "").count == 2)
        #expect(screen.visible(entries, filter: .blocked, search: "").isEmpty)
    }

    @Test("a decision made on the page shows after the next evaluation and in the filter")
    func decisionShowsAfterTheNextEvaluation() async {
        let graph = graph([record("a.example.com", "/bin/one", first: 9, last: 8), record("b.example.com", "/bin/two", first: 9, last: 7)])
        let screen = graph.appsScreen
        await screen.evaluate(showing: "/bin/one")
        #expect(screen.standings["/bin/one"]?.access == .ask)
        let before = screen.token
        screen.setAccess(.block, for: "/bin/one")
        #expect(screen.problem == nil)
        #expect(screen.token != before, "the page re-reads at once")
        await screen.evaluate(showing: "/bin/one")
        #expect(screen.standings["/bin/one"]?.access == .block)
        #expect(screen.visible(screen.entries, filter: .blocked, search: "").map(\.name) == ["one"])
        #expect(screen.placeStatuses.count == 1, "only the shown app's places are worked out")
    }

    @Test("new apps are the ones first seen in the last day, unless everything is new")
    func newAppsAreTheOnesFirstSeenInTheLastDay() {
        let day: TimeInterval = 86_400
        let old = record("a.example.com", "/bin/old", first: 3 * day, last: 60)
        let new = record("b.example.com", "/bin/new", first: 3600, last: 60)
        #expect(graph([old, new]).appsScreen.newApps().map(\.name) == ["new"])
        #expect(graph([new]).appsScreen.newApps().isEmpty, "on the first day the word says nothing")
    }

    @Test("what is new since an update shows only for an app whose update was seen")
    func changesShowOnlyAfterAnUpdate() async {
        let graph = graph([])
        let screen = graph.appsScreen
        let traffic = FakeTraffic()
        graph.monitor.feed.trafficSource = traffic
        await screen.readChanges(sinceUpdateOf: "/bin/one")
        #expect(screen.sinceUpdate == nil, "the service saw no update")
        #expect(traffic.lastActivityQuery?.sinceUpdate == true)
        let row = ProgramActivityRow(process: "/bin/one", kind: .updated, firstSeen: 1, usualPerDay: 0, newServerCount: 0, newServers: [], updates: [50])
        traffic.activity = TrafficNewActivity(since: 50, until: 100, historyStart: 0, recording: true, programs: [row], programCount: 1)
        await screen.readChanges(sinceUpdateOf: "/bin/one")
        #expect(screen.sinceUpdate == row)
        await screen.readChanges(sinceUpdateOf: "/bin/two")
        #expect(screen.sinceUpdate == nil, "another app's update is not this one's")
    }
}
