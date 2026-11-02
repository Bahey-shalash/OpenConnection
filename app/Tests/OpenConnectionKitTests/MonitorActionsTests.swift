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
}
