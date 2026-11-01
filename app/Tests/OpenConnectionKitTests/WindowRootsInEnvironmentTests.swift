import AppKit
import SwiftUI
import XCTest
@testable import OpenConnectionKit

/// Each window's root draws with the graph's parts in its environment: a part it or its children ask for and do not get would stop the
/// test process here, instead of the app when that window first opens.
@MainActor final class WindowRootsInEnvironmentTests: XCTestCase {
    private func draw(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 1200, height: 800))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }
    func testTheMenuBarItemAndTheControlCenterDraw() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        draw(MenuBarLabel().appParts(graph))
        draw(MenuBarContent().appParts(graph))
        draw(MenuBarContent(detached: true).appParts(graph))
    }
    func testTheAlertAndDNSWindowsDraw() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        draw(AlertWindowView().appParts(graph))
        draw(DNSDashboardView().appParts(graph))
        draw(DNSLogView().appParts(graph))
    }
    func testTheAboutWindowAsksForNothing() { draw(AboutView()) }
    func testTheSettingsWindowDraws() {
        draw(SettingsView().appParts(AppGraph.testing(notifier: RecordingNotifier())))
    }
    func testEveryPageOfTheMainWindowDraws() {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        let pages: [MainDestination] = [
            .destinations, .alerts, .rules(.all), .rules(.denied), .blocklists, .subscriptions(), .dns, .profiles, .status(.components), .status(.service),
            .status(.simulation), .status(.alerts), .activity
        ]
        for page in pages { draw(MainWindowView(start: page).appParts(graph)) }
    }
    func testTheMonitorWindowDraws() {
        draw(MonitorWindowView().appParts(AppGraph.testing(notifier: RecordingNotifier())))
    }
}
