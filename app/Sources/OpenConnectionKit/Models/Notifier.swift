import Foundation
import AppKit
import UserNotifications

/// Categories that Settings > Notifications can switch off.
public enum NotificationKind: String, Sendable, CaseIterable {
    case connectionAlert, alertTimeout, profileSwitch, silentMode, subscription, ruleNotification
}

/// Where notifications and rule sounds go. The system implementation talks to the user's notification center and plays
/// built-in macOS sounds; tests use `RecordingNotifier`.
@MainActor public protocol UserNotifying: AnyObject {
    func post(kind: NotificationKind, title: String, body: String)
    func playSound(named name: String)
}

@MainActor public final class RecordingNotifier: UserNotifying {
    public private(set) var posted: [(kind: NotificationKind, title: String, body: String)] = []
    public private(set) var sounds: [String] = []
    public init() {}
    public func post(kind: NotificationKind, title: String, body: String) { posted.append((kind, title, body)) }
    public func playSound(named name: String) { sounds.append(name) }
}

/// Posts through `UNUserNotificationCenter` when the process is a real app bundle (not a test runner or a bare executable). A test runner is
/// not an `.app`, and test graphs use `RecordingNotifier`, so nothing here looks for a test framework.
@MainActor public final class SystemNotifier: UserNotifying {
    private var asked = false
    public init() {}
    private var available: Bool {
        ProcessInfo.processInfo.environment["OPENCONNECTION_NO_NOTIFICATIONS"] == nil && Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }
    public func post(kind: NotificationKind, title: String, body: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: "\(kind.rawValue)-\(UUID().uuidString)", content: content, trigger: nil))
    }
    /// Sound names map to system sounds. `Default` is the system alert sound.
    public func playSound(named name: String) {
        if name == "Default" || NSSound(named: NSSound.Name(name)) == nil { NSSound.beep() } else { NSSound(named: NSSound.Name(name))?.play() }
    }
}

/// Delivers the two presentation actions of rules: Show Notification and Play Sound. A rule's flags fire once per connection.
@MainActor public final class RuleActionDispatcher {
    private let store: RuleStore
    public var notifier: any UserNotifying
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
        if rule.notify == true && n.enableShowNotificationRules && store.isActive(rule) {
            notifier.post(kind: .ruleNotification, title: tr("Rule matched"), body: tr("%@ → %@ was %@.", process, host, outcome))
        }
        if rule.playSound == true && n.enablePlaySoundRules && store.isActive(rule) { notifier.playSound(named: n.soundName) }
    }
}
