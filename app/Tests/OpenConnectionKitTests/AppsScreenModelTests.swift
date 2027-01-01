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
        graph.destinations.show(records)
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

    /// The numbers of an app fell behind the service's after the first 20,000 places, and nothing on the page told why.
    @Test("the page says when it counts only the places seen last")
    func cutListIsToldOf() async {
        let graph = graph([])
        let traffic = FakeTraffic()
        graph.destinations.source = { traffic }
        func row(_ n: Int) -> TrafficDestinationRow {
            TrafficDestinationRow(
                process: "/bin/one", host: "h\(n).example", firstSeen: 1, lastSeen: 2, connections: 1, allowed: 1, denied: 0, bytesIn: 1, bytesOut: 0)
        }
        traffic.destinationRows = [row(0)]
        await graph.destinations.refresh()
        #expect(graph.appsScreen.cutNote == nil && graph.appsScreen.entries.count == 1)
        traffic.destinationRows = (0...DestinationLog.maximumRecords).map(row)
        await graph.destinations.refresh()
        #expect(graph.appsScreen.cutNote != nil && graph.appsScreen.entries.first?.places.count == DestinationLog.maximumRecords)
    }

    @Test("a decision about one site can be forgotten, and a wider rule cannot be from there")
    func decisionAboutASiteIsForgotten() async throws {
        let (site, other) = (record("a.example.com", "/bin/one", first: 9, last: 8), record("b.example.com", "/bin/one", first: 9, last: 8))
        let graph = graph([site, other])
        let screen = graph.appsScreen
        screen.block(site)
        screen.blockForEveryApp(other, history: graph.history)
        await screen.evaluate(showing: "/bin/one")
        #expect(screen.placeStatuses[site.key]?.kind == .blocked && screen.placeStatuses[other.key]?.kind == .blocked)
        #expect(screen.decision(on: site) != nil && screen.decision(on: other) == nil)
        screen.forget(other)
        screen.forget(site)
        await screen.evaluate(showing: "/bin/one")
        #expect(screen.decision(on: site) == nil && screen.placeStatuses[site.key]?.kind != .blocked)
        #expect(screen.placeStatuses[other.key]?.kind == .blocked)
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
        let screen = graph([old]).appsScreen
        #expect(screen.show(app: "/usr/bin/curl") != nil && screen.entries.count == 2)
        #expect(screen.newApps().isEmpty, "brought by hand, and it never connected")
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

    @Test("the places are grouped once per change of them")
    func placesAreGroupedOncePerChange() {
        let graph = graph([record("a.example.com", "/bin/one", first: 9, last: 8)])
        let screen = graph.appsScreen
        for _ in 0..<4 { _ = (screen.entries, screen.newApps(), screen.entry("/bin/one")) }
        #expect(screen.timesWorkedOut == 1)
        let calls = Calls.ofChange { _ = screen.entries }
        graph.destinations.show(graph.destinations.records + [DestinationsScreenFakes.record("b.example.com", path: "/bin/two")])
        #expect(calls.count == 1)
        #expect(screen.entries.count == 2 && screen.timesWorkedOut == 2)
    }

    @Test("the rules are asked again after a change or a while, and not every few seconds")
    func rulesAreAskedAgainOnlyAfterAChange() async throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(notifier: RecordingNotifier(), clock: clock)
        let screen = graph.appsScreen
        screen.readSignature = { _ in nil }
        func see(_ host: String, _ path: String, bytes: UInt64) {
            var place = DestinationsScreenFakes.record(host, path: path)
            place.bytesReceived = bytes
            graph.destinations.show(graph.destinations.records + [place])
        }
        see("a.example.com", "/bin/one", bytes: 1)
        let task = Task { await screen.keepFresh(showing: "/bin/one") }
        defer { task.cancel() }
        /// Lets one round pass.
        func round() async {
            await clock.waitForSleepers(1)
            clock.advance(by: 5)
            for _ in 0..<20 { await Task.yield() }
            await clock.waitForSleepers(1)
        }
        await round()
        #expect(screen.timesEvaluated == 1)
        see("a.example.com", "/bin/one", bytes: 900)
        await round()
        #expect(screen.timesEvaluated == 1, "more bytes to the same place ask nothing new")
        see("b.example.com", "/bin/one", bytes: 1)
        await round()
        #expect(screen.timesEvaluated == 2, "a new place of the app that shows")
        try graph.store.repository.add(Rule(id: "r", action: .deny), approved: true)
        await round()
        #expect(screen.timesEvaluated == 3, "a new rule")
        #expect(screen.standings["/bin/one"]?.access == .block)
        for _ in 0..<6 { await round() }
        #expect(screen.timesEvaluated == 4, "a rule with an end may have run out")
    }
}
