import Foundation
import AppKit
import UserNotifications

/// Categories that Settings > Notifications can switch off.
public enum NotificationKind: String, Sendable, CaseIterable {
    case connectionAlert, alertTimeout, profileSwitch, subscription, ruleNotification
}

/// The place of a notification that later ones about the same thing take over.
public struct NotificationSlot: Equatable, Sendable {
    /// The next notification with this identifier replaces the one before.
    public let identifier: String
    /// Notifications of one thread are stacked by macOS.
    public let thread: String
}

/// Where notifications and rule sounds go. The system implementation talks to the user's notification center and plays
/// built-in macOS sounds; tests use `RecordingNotifier`.
@MainActor public protocol UserNotifying: AnyObject {
    /// `slot` is nil for a notification that stands on its own.
    func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?)
    func playSound(named name: String)
}
extension UserNotifying {
    public func post(kind: NotificationKind, title: String, body: String) { post(kind: kind, title: title, body: body, slot: nil) }
}

/// Posts through `UNUserNotificationCenter` when the process is a real app bundle (not a test runner or a bare executable). A test runner is
/// not an `.app`, and test graphs use `RecordingNotifier`, so nothing here looks for a test framework.
@MainActor public final class SystemNotifier: UserNotifying {
    private var asked = false
    public init() {}
    private var available: Bool {
        DevelopmentSwitches.current["OPENCONNECTION_NO_NOTIFICATIONS"] == nil && Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }
    public func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = slot.map { "\(kind.rawValue)-\($0.thread)" } ?? ""
        center.add(UNNotificationRequest(identifier: "\(kind.rawValue)-\(slot?.identifier ?? UUID().uuidString)", content: content, trigger: nil))
    }
    /// Sound names map to system sounds. `Default` is the system alert sound.
    public func playSound(named name: String) {
        if name == "Default" || NSSound(named: NSSound.Name(name)) == nil { NSSound.beep() } else { NSSound(named: NSSound.Name(name))?.play() }
    }
}

/// Delivers the two presentation actions of rules: Show Notification and Play Sound. Each connection counts once; `RuleNotices` keeps a busy app
/// from filling Notification Center.
@MainActor public final class RuleActionDispatcher {
    private let store: RuleStore
    public var notifier: any UserNotifying
    private lazy var notices = RuleNotices(clock: store.mirror.clock, isWanted: { [weak self] in self?.showsNotification($0) ?? false }) {
        [weak self] title, body, slot in self?.notifier.post(kind: .ruleNotification, title: title, body: body, slot: slot)
    }
    private var seen = Set<String>()
    private var seenOrder: [String] = []
    /// Connection IDs remembered. When it is full the oldest half is forgotten, so a long run keeps notifying.
    var maximumSeen = 50_000
    public init(store: RuleStore, notifier: any UserNotifying) {
        self.store = store
        self.notifier = notifier
    }

    /// Call for each connection the first time it is seen with the rule that decided it.
    public func connectionSeen(id: String, ruleID: String?, process: String, host: String, outcome: String) {
        guard let ruleID, let rule = store.rule(ruleID), seen.insert(id).inserted else { return }
        seenOrder.append(id)
        if seenOrder.count > maximumSeen {
            let drop = seenOrder.prefix(max(1, maximumSeen / 2))
            for old in drop { seen.remove(old) }
            seenOrder.removeFirst(drop.count)
        }
        let n = store.settings.notifications
        if showsNotification(ruleID) { notices.connectionSeen(ruleID: ruleID, process: process, host: host, outcome: outcome) }
        if rule.playSound == true && n.enablePlaySoundRules && store.isActive(rule) { notifier.playSound(named: n.soundName) }
    }
    private func showsNotification(_ ruleID: String) -> Bool {
        guard let rule = store.rule(ruleID) else { return false }
        return rule.notify == true && store.settings.notifications.enableShowNotificationRules && store.isActive(rule)
    }
}
