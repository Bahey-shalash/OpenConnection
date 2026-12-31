import Foundation
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// A click on a notification opens what it is about, and a question's notification leaves with the question.
@MainActor struct NotificationRouterTests {
    @MainActor private final class Windows {
        var opened: [String] = []
    }
    private let notifier = RecordingNotifier()
    private let windows = Windows()
    private let graph = AppGraph.testing(clock: ManualClock())
    private let router: NotificationRouter

    init() {
        let windows = windows
        router = NotificationRouter(
            navigator: graph.navigator, alerts: graph.alerts, destinations: graph.destinationsScreen, notifier: notifier)
        graph.navigator.windowOpener = { windows.opened.append($0) }
    }
    private func request(_ flow: String, path: String) -> AlertRequest {
        AlertRequest(flowID: flow, processPath: path, remoteAddress: "192.0.2.1", remotePort: 443)
    }
    private func click(_ target: NotificationTarget) throws {
        let onClick = try #require(notifier.onClick)
        onClick(target)
    }

    @Test("a click on a question brings that question in front")
    func questionComesInFront() throws {
        let first = request("1", path: "/bin/a")
        let second = request("2", path: "/bin/b")
        graph.alerts.enqueue(first)
        graph.alerts.enqueue(second)
        graph.alerts.queue.minimize()
        try click(.question(second.id, app: "/bin/b"))
        #expect(graph.alerts.queue.current?.id == second.id)
        #expect(!graph.alerts.queue.isMinimized)
        #expect(windows.opened == [AppWindow.alert.id])
        #expect(graph.alerts.keyboard.answers, "the click asked for the question, so the keys answer it")
    }

    @Test("a click on an answered question shows what was decided about the app")
    func answeredQuestionShowsTheApp() throws {
        try click(.question(UUID(), app: "/bin/a"))
        #expect(graph.navigator.pending == .apps("/bin/a"))
        try click(.question())
        #expect(graph.navigator.pending == .destinations)
        #expect(!windows.opened.contains(AppWindow.alert.id))
    }

    @Test("the other notifications open their pages")
    func otherNotificationsOpenTheirPages() throws {
        let places: [(NotificationTarget, MainDestination)] = [
            (.app(path: "/bin/a"), .apps("/bin/a")), (.history(search: "curl"), .destinations), (.onlineLists, .subscriptions()), (.profiles, .profiles)
        ]
        for (target, destination) in places {
            try click(target)
            #expect(graph.navigator.pending == destination)
        }
        #expect(graph.destinationsScreen.state.search == "curl")
    }

    @Test("the notification of a question goes once the question left")
    func questionNotificationIsWithdrawn() async {
        let first = request("1", path: "/bin/a")
        let second = request("2", path: "/bin/b")
        graph.alerts.enqueue(first)
        graph.alerts.enqueue(second)
        await until("the router has seen both") { [graph] in graph.alerts.queue.pending.count == 2 }
        await Task.yield()
        graph.alerts.dismissCurrent()
        let gone = "connectionAlert-question-\(first.id.uuidString)"
        await until("the first notification goes") { [notifier] in notifier.withdrawn.contains(gone) }
        #expect(!notifier.withdrawn.contains("connectionAlert"))
        graph.alerts.dismissCurrent()
        await until("and the one that names none") { [notifier] in notifier.withdrawn.contains("connectionAlert") }
    }

    @Test("Settings knows when macOS refuses notifications")
    func settingsKnowARefusal() async {
        let refusing = RecordingNotifier()
        refusing.refused = true
        let graph = AppGraph.testing(notifier: refusing)
        await graph.store.settingsStore.refreshNotificationPermission()
        #expect(graph.store.settingsStore.notificationsRefused)
        refusing.refused = false
        await graph.store.settingsStore.refreshNotificationPermission()
        #expect(!graph.store.settingsStore.notificationsRefused)
    }
}
