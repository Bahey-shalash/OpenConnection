import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// A blocklist that cannot be updated: said once, only when it keeps failing, and only when asked for.
@MainActor struct ListFailureNoticesTests {
    private func list(failures: Int) -> SubscriptionInfo {
        SubscriptionInfo(
            descriptor: SubscriptionDescriptor(id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "g"),
            phase: failures == 0 ? .upToDate : .failing, consecutiveFailures: failures)
    }
    private func rig() -> (AppGraph, ListFailureNotices, RecordingNotifier) {
        let notifier = RecordingNotifier()
        let graph = AppGraph.testing(notifier: notifier)
        return (graph, ListFailureNotices(repository: graph.store.repository, settings: graph.store.settingsStore, notifier: notifier), notifier)
    }

    @Test("one failed update says nothing, the second in a row is told once")
    func aLastingFailureIsToldOnce() {
        let (_, notices, notifier) = rig()
        notices.check([list(failures: 1)])
        #expect(notifier.posted.isEmpty)
        for failures in 2...4 { notices.check([list(failures: failures)]) }
        #expect(notifier.posted.map(\.kind) == [.subscription])
    }

    @Test("a list that recovered and fails again is news again")
    func aNewFailureAfterRecoveryIsToldAgain() {
        let (_, notices, notifier) = rig()
        for failures in [2, 0, 1, 2] { notices.check([list(failures: failures)]) }
        #expect(notifier.posted.count == 2)
    }

    @Test("with the notification off nothing is sent, and turning it on tells what still fails")
    func theSwitchIsFollowed() {
        let (graph, notices, notifier) = rig()
        graph.store.settings.notifications.listFailures = false
        notices.check([list(failures: 3)])
        #expect(notifier.posted.isEmpty)
        graph.store.settings.notifications.listFailures = true
        notices.check([list(failures: 3)])
        #expect(notifier.posted.count == 1)
    }

    @Test("a group made inactive is never active, not even for a moment")
    func aGroupMadeInactiveStartsInactive() throws {
        let (graph, _, _) = rig()
        let group = try graph.store.repository.addGroup(name: "Later", enabled: false)
        #expect(graph.store.repository.groups.first { $0.id == group.id }?.enabled == false)
    }
}
