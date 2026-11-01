import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The monitor's first open, its middle column and its composed actions, moved out of the view.
@MainActor final class MonitorWindowPolicyTests: XCTestCase {
    private func make() -> MonitorScreenModel {
        let model = MonitorScreenModel()
        var prefs = AppSettings.Monitor()
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        return model
    }

    func testTheFirstOpenOfARunShowsTheMapAndLaterOpensLeaveTheChoiceAlone() {
        let model = make()
        model.showLog = true
        XCTAssertEqual(model.centre, .log)
        model.prepareForOpen(environment: [:])
        XCTAssertEqual(model.centre, .map)
        XCTAssertFalse(model.showLog)
        model.setLogShown(true)
        model.prepareForOpen(environment: [:])
        XCTAssertEqual(model.centre, .log, "after the first open the toolbar decides")
    }
    func testTheLaunchEnvironmentCanAskForTheMapOnEveryOpen() {
        let model = make()
        model.prepareForOpen(environment: [:])
        model.setLogShown(true)
        model.prepareForOpen(environment: ["OPENCONNECTION_SHOW_MAP": "1"])
        XCTAssertEqual(model.centre, .map)
        model.setLogShown(true)
        model.prepareForOpen(environment: ["OPENCONNECTION_SHOW_MAP": "0"])
        XCTAssertEqual(model.centre, .log)
    }
    func testTheMapAndTheLogReplaceEachOther() {
        let model = make()
        model.showLog = false
        XCTAssertEqual(model.centre, .none)
        model.setMapShown(true)
        XCTAssertEqual(model.centre, .map)
        model.setLogShown(true)
        XCTAssertEqual(model.centre, .log)
        XCTAssertFalse(model.geo.visible)
        model.setMapShown(true)
        XCTAssertFalse(model.showLog)
        model.setMapShown(false)
        XCTAssertEqual(model.centre, .none)
        model.setLogShown(true)
        model.setLogShown(false)
        XCTAssertEqual(model.centre, .none)
    }
    func testAFilterButtonTurnsItsFilterOnAndBackToAll() {
        let model = make()
        model.toggleFilter(.denied)
        XCTAssertEqual(model.filter, .denied)
        model.toggleFilter(.incoming)
        XCTAssertEqual(model.filter, .incoming)
        model.toggleFilter(.incoming)
        XCTAssertEqual(model.filter, .all)
    }

    /// Counts how many times the simulation re-evaluates its one flow.
    private func countingRefreshes(_ graph: AppGraph) -> () -> Int {
        graph.simulation.simulate()
        var count = 0
        graph.simulation.onDecision = { _, _ in count += 1 }
        return { count }
    }
    func testAVerdictOnARowAddsTheRuleAndRefreshesTheSimulation() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.monitor.feed.readPreferences = { AppSettings.Monitor() }
        let refreshes = countingRefreshes(graph)
        var row = MonitorRow(id: "r", level: .process, title: "curl")
        row.subtitle = "/usr/bin/curl"
        graph.monitorActions.apply(.deny, to: row, for: .permanent)
        XCTAssertEqual(refreshes(), 1)
    }
    func testAllowingFromTheLogAddsATemporaryRuleAndRefreshesTheSimulation() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let refreshes = countingRefreshes(graph)
        let before = graph.store.rules.count
        graph.monitorActions.allowTemporarily(
            MonitorConnection(id: "1", processPath: "/usr/bin/curl", host: "a.example.com", remoteAddress: "192.0.2.1", firstSeen: Date()))
        XCTAssertEqual(graph.store.rules.count, before + 1)
        XCTAssertEqual(graph.verdicts.active.count, 1)
        XCTAssertEqual(refreshes(), 1)
    }
}
