import Foundation
import PolicyWire

/// Tells the person once when a blocklist keeps failing to update. Home lists the problem as well; this is for when no window is open.
@MainActor final class ListFailureNotices {
    /// One failed try is normal, for example on a train. The second in a row is news.
    static let failuresBeforeNotice = 2
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let notifier: any UserNotifying
    /// Lists already reported. A list leaves when it updates again, so a later failure is news again.
    var reported = Set<String>()

    init(repository: RuleRepository, settings: SettingsStore, notifier: any UserNotifying) {
        self.repository = repository
        self.settings = settings
        self.notifier = notifier
    }

    func check(_ lists: [SubscriptionInfo]) {
        let failing = lists.filter { $0.phase == .failing && $0.consecutiveFailures >= Self.failuresBeforeNotice }
        reported.formIntersection(failing.map(\.descriptor.id))
        guard settings.settings.notifications.listFailures else { return }
        for list in failing where reported.insert(list.descriptor.id).inserted {
            notifier.post(
                kind: .subscription, title: tr("“%@” could not be updated", repository.groupName(list.descriptor.groupID)),
                body: tr("What it already blocks stays blocked."), slot: NotificationSlot(identifier: list.descriptor.id, thread: "lists"))
        }
    }
}
