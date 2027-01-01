import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The monitor's composed actions: a verdict on a row adds a rule.
@MainActor struct MonitorActionsTests {
    @Test("a row shows the verdict given to it until the rule goes, and Undo takes the rule back")
    func rowShowsTheVerdictGivenToIt() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var preferences = AppSettings.Monitor()
        preferences.range = .all
        graph.monitor.feed.readPreferences = { [preferences] in preferences }
        await graph.monitor.loadDemoHistory()
        let row = try #require(graph.monitor.rows.first { $0.level == .process })
        let before = graph.store.rules.map(\.id)
        #expect(graph.monitorActions.verdict(for: row) == nil)
        graph.monitorActions.apply(.deny, to: row, for: .permanent)
        #expect(graph.monitorActions.verdict(for: row) == .deny)
        #expect(graph.store.rules.count == before.count + 1)
        #expect(graph.history.said?.offersUndo == true)
        graph.history.undo()
        #expect(graph.monitorActions.verdict(for: row) == nil)
        #expect(graph.store.rules.map(\.id) == before)
    }

    @Test("a decision made in a row's menu shows on the row's chip")
    func menuDecisionShowsOnTheRow() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var preferences = AppSettings.Monitor()
        preferences.range = .all
        graph.monitor.feed.readPreferences = { [preferences] in preferences }
        await graph.monitor.loadDemoHistory()
        let row = try #require(graph.monitor.rows.first { $0.level == .process })
        _ = try graph.store.repository.add(Rule(id: "r", action: .deny, destination: Destination(.host, "a.example.com")))
        graph.monitorActions.remember(.deny, for: row)
        #expect(graph.monitorActions.verdict(for: row) == nil, "no choice was made, so no rule is its verdict")
        SiteActions(repository: graph.store.repository, verdicts: graph.verdicts, history: graph.history)
            .blockForApp([SiteTarget(host: "a.example.com", app: "/bin/app")])
        graph.monitorActions.remember(.deny, for: row)
        #expect(graph.monitorActions.verdict(for: row) == .deny)
    }

    @Test("sites dropped together are blocked for every app in one step")
    func sitesDroppedTogetherAreOneStep() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitorActions.blockForEveryApp([])
        #expect(graph.history.undoName == nil)
        graph.monitorActions.blockForEveryApp(["ads.example.com", "track.example.net"])
        #expect(graph.store.rules.compactMap { $0.destination?.value } == ["ads.example.com", "track.example.net"])
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
        #expect(graph.store.blocklists.isEmpty)
    }

    @Test("an app dropped on Blocking is blocked, and Undo lets it connect again")
    func anAppDroppedOnBlockingIsBlocked() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitorActions.block([.app("/usr/bin/curl")])
        let rule = graph.store.rules.first
        #expect(rule?.action == .deny && rule?.process?.path == "/usr/bin/curl" && rule?.destination == nil)
        #expect(graph.history.said?.text == tr("%@ is blocked from now on", "curl"))
        graph.monitorActions.block([.app("/usr/bin/curl")])
        #expect(graph.store.rules.count == 1, "a second time replaces the rule")
        graph.history.undo()
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
        graph.monitorActions.block([.app("/oc-test/Nothing.app")])
        #expect(graph.store.rules.isEmpty)
        #expect(graph.history.said?.text == tr("%@ is not an app that can be run.", "Nothing.app"))
    }

    /// The row "Safari" under a site shows what Safari and that site did, so its Allow and Block are about that and not about all of Safari.
    @Test("a verdict on an app under a site covers that site only")
    func verdictOnAnAppUnderASiteCoversThatSiteOnly() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var preferences = AppSettings.Monitor()
        preferences.range = .all
        preferences.hierarchy = .domain
        graph.monitor.feed.readPreferences = { [preferences] in preferences }
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("1", process: "/usr/bin/curl", host: "a.example.org", domain: "example.org", lastSeen: 1_800_000_000)]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        let site = try #require(graph.monitor.rows.first)
        let app = try #require(site.children?.first)
        graph.monitorActions.apply(.allow, to: app, for: .permanent)
        let rule = try #require(graph.store.rules.first)
        #expect(rule.process?.path == "/usr/bin/curl")
        #expect(rule.destination == Destination(.domain, "example.org"))
        #expect(graph.history.said?.text == MonitorActions.said(.allow, "curl → example.org", .permanent))
    }

    /// A menu stays open while the list moves on: the connections of its row may have left the range by the time an entry is picked.
    @Test("a verdict on a row whose connections have left the list never holds for every app", arguments: [MonitorHierarchy.domain, .process])
    func verdictOnARowWhoseConnectionsHaveGone(hierarchy: MonitorHierarchy) async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var preferences = AppSettings.Monitor()
        preferences.range = .all
        preferences.hierarchy = hierarchy
        graph.monitor.feed.readPreferences = { [preferences] in preferences }
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("1", process: "/usr/bin/curl", host: "a.example.org", domain: "example.org", lastSeen: 1_800_000_000)]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        let top = try #require(graph.monitor.rows.first)
        let under = try #require(top.children?.first)
        traffic.rows = []
        await graph.monitor.refresh()
        #expect(graph.monitor.rows.isEmpty)

        graph.monitorActions.apply(.allow, to: under, for: .permanent)
        let rule = try #require(graph.store.rules.first)
        #expect(rule.process?.path == "/usr/bin/curl")
        #expect(rule.destination == Destination(.domain, "example.org"))

        // A site's own row names no app: without its connections nobody knows whether it was one app or many.
        guard hierarchy == .domain else { return }
        graph.monitorActions.apply(.deny, to: top, for: .permanent)
        #expect(graph.store.rules.count == 1, "nothing is made from it")
        #expect(graph.verdicts.lastError == errorText(StoreError.notFound))
    }

    @Test("a verdict that another rule still overrules is not reported as in force")
    func aVerdictThatCannotWinIsNotReported() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        var preferences = AppSettings.Monitor()
        preferences.range = .all
        graph.monitor.feed.readPreferences = { [preferences] in preferences }
        let group = try graph.store.addGroup(name: "Mine", isBlocklist: false)
        var block = Rule(id: "group-block", action: .deny, priority: 2, destination: Destination(.host, "a.example.org"))
        block.process = IdentityPattern(path: "/usr/bin/curl")
        block.groupID = group.id
        try graph.store.add(block, approved: true)
        let traffic = FakeTraffic()
        traffic.rows = [
            try FakeTraffic.row(
                "1", process: "/usr/bin/curl", host: "a.example.org", domain: nil, outcome: .denied, rule: "group-block", lastSeen: 1_800_000_000)
        ]
        graph.monitor.feed.trafficSource = traffic
        await graph.monitor.refresh()
        let row = try #require(graph.monitor.rows.first?.children?.first)
        graph.monitorActions.apply(.allow, to: row, for: .permanent)
        #expect(graph.verdicts.lastError != nil)
        #expect(graph.history.said?.text != MonitorActions.said(.allow, row.title, .permanent))
    }
}
