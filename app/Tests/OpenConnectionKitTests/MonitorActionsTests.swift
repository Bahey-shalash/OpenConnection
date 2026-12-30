import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The monitor's composed actions: a verdict on a row or a connection adds a rule and refreshes the simulation.
@MainActor struct MonitorActionsTests {
    @Test("a verdict on a row adds the rule and refreshes the simulation")
    func verdictOnARowAddsTheRuleAndRefreshesTheSimulation() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.feed.readPreferences = { AppSettings.Monitor() }
        let refreshes = graph.countingSimulationRefreshes()
        var row = MonitorRow(id: "r", level: .process, title: "curl")
        row.subtitle = "/usr/bin/curl"
        graph.monitorActions.apply(.deny, to: row, for: .permanent)
        #expect(refreshes() == 1)
    }

    @Test("allowing from the log adds a temporary rule and refreshes the simulation")
    func allowingFromTheLogAddsATemporaryRuleAndRefreshesTheSimulation() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let refreshes = graph.countingSimulationRefreshes()
        let before = graph.store.rules.count
        graph.monitorActions.allowTemporarily(
            MonitorConnection(id: "1", processPath: "/usr/bin/curl", host: "a.example.com", remoteAddress: "192.0.2.1", firstSeen: Date()))
        #expect(graph.store.rules.count == before + 1)
        #expect(graph.verdicts.active.count == 1)
        #expect(refreshes() == 1)
    }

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
        let refreshes = graph.countingSimulationRefreshes()
        graph.monitorActions.block([.app("/usr/bin/curl")])
        let rule = graph.store.rules.first
        #expect(rule?.action == .deny && rule?.process?.path == "/usr/bin/curl" && rule?.destination == nil)
        #expect(graph.history.said?.text == tr("%@ is blocked from now on", "curl"))
        #expect(refreshes() == 1)
        graph.monitorActions.block([.app("/usr/bin/curl")])
        #expect(graph.store.rules.count == 1, "a second time replaces the rule")
        graph.history.undo()
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
        graph.monitorActions.block([.app("/oc-test/Nothing.app")])
        #expect(graph.store.rules.isEmpty)
        #expect(graph.history.said?.text == tr("%@ is not an app that can be run.", "Nothing.app"))
    }
}
