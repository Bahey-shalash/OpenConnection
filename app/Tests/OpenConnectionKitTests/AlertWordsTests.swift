import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What the app says about a question and its answer where the question itself is not to be seen: who asked, and who called whom.
@MainActor struct AlertWordsTests {
    private let notifier = RecordingNotifier()
    private let store = makeStore()
    private func alerts(_ request: AlertRequest) -> AlertCoordinator {
        let alerts = AlertCoordinator()
        alerts.context.notifier = notifier
        alerts.context.authoring = store.repository
        alerts.context.settings = { [store] in store.settings.alert }
        alerts.enqueue(request)
        return alerts
    }
    private func request(_ direction: Direction) -> AlertRequest {
        AlertRequest(
            flowID: "f", processPath: "/usr/sbin/sshd", processCodeID: "com.apple.sshd", remoteAddress: "203.0.113.7", remotePort: 22,
            direction: direction)
    }

    @Test(
        "a question about an incoming connection does not say that the app wants to connect", .shippedCatalogue(),
        arguments: [
            (Direction.incoming, "An app wants to accept a connection", "sshd ← 203.0.113.7"), (.outgoing, "An app wants to connect", "sshd → 203.0.113.7")
        ])
    func theQuestionSaysWhoCalls(direction: Direction, title: String, body: String) async {
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 1
        let alerts = alerts(request(direction))
        #expect(notifier.posted.map(\.title) == [title] && notifier.posted.map(\.body) == [body])
        await alerts.tick()
        #expect(notifier.posted.last?.title == "Connection blocked automatically" && notifier.posted.last?.body == body)
    }

    @Test(
        "nor does what an answer did", .shippedCatalogue(),
        arguments: [
            (Action.allow, false, "Allowed sshd to accept a connection from 203.0.113.7."),
            (.deny, false, "Blocked sshd from accepting a connection from 203.0.113.7."),
            (.allow, true, "sshd can accept connections from 203.0.113.7 from the next try on."),
            (.deny, true, "sshd stays blocked from accepting connections from 203.0.113.7.")
        ])
    func theAnswerSaysWhoCalls(action: Action, isLate: Bool, words: String) async {
        let request = request(.incoming)
        let alerts = alerts(isLate ? request.turnedLate() : request)
        await alerts.submit(action)
        #expect(alerts.queue.current == nil && alerts.status.hasPrefix(words))
    }

    @Test("nor does Home", .shippedCatalogue())
    func homeSaysWhoCalls() {
        let graph = AppGraph.testing()
        graph.alerts.enqueue(request(.incoming))
        #expect(graph.home.needs.first?.title == "sshd wants to accept an incoming connection from 203.0.113.7")
    }

    @Test("the program that connects for another is named with it, and a block of the app with every helper names the app", .shippedCatalogue())
    func theHelperIsNamed() async {
        let request = AlertRequest(
            flowID: "f", processPath: "/usr/bin/xcodebuild", processCodeID: "com.apple.dt.xcodebuild", helperPath: "/usr/bin/git",
            helperCodeID: "com.apple.git", remoteAddress: "203.0.113.7", remotePort: 443)
        #expect(AlertRuleBuilder.summary(for: request) == "xcodebuild via git wants to connect to 203.0.113.7 on port 443")
        let alerts = alerts(request)
        #expect(notifier.posted.map(\.body) == ["xcodebuild via git → 203.0.113.7"])
        await alerts.submit(.allow)
        #expect(alerts.receipt?.app == "xcodebuild via git" && alerts.status.hasPrefix("Allowed xcodebuild via git to 203.0.113.7."))
        alerts.enqueue(request)
        await alerts.denyAnyConnection()
        #expect(alerts.receipt?.app == "xcodebuild")
    }
}
