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
    /// `slot` is nil for a notification whose place its target or kind decides. `target` is what a click opens, nil for what the kind opens.
    func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?, target: NotificationTarget?)
    func playSound(named name: String)
    /// Takes delivered notifications away, by their identifiers.
    func withdraw(identifiers: [String])
    /// Called with what a clicked notification opens.
    var onClick: (@MainActor (NotificationTarget) -> Void)? { get set }
    /// Whether macOS was told not to show this app's notifications.
    func isRefused() async -> Bool
}
extension UserNotifying {
    public func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot? = nil, target: NotificationTarget? = nil) {
        post(kind: kind, title: title, body: body, slot: slot, target: target)
    }
}

/// Posts through `UNUserNotificationCenter` when the process is a real app bundle (not a test runner or a bare executable). A test runner is
/// not an `.app`, and test graphs use `RecordingNotifier`, so nothing here looks for a test framework.
@MainActor public final class SystemNotifier: UserNotifying {
    private var asked = false
    public var onClick: (@MainActor (NotificationTarget) -> Void)?
    private var clicks: NotificationClicks?
    /// The delegate is set here, while the app launches, so that the click that opened it is heard as well.
    public init() {
        guard Self.available else { return }
        let clicks = NotificationClicks { [weak self] target in self?.onClick?(target) }
        self.clicks = clicks
        UNUserNotificationCenter.current().delegate = clicks
    }
    private static var available: Bool {
        DevelopmentSwitches.current["OPENCONNECTION_NO_NOTIFICATIONS"] == nil && Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
    }
    public func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?, target: NotificationTarget?) {
        guard Self.available else { return }
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
        let place = kind.place(slot: slot, target: target)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = place.thread
        content.userInfo = (target ?? kind.target).userInfo
        center.add(UNNotificationRequest(identifier: place.identifier, content: content, trigger: nil))
    }
    public func withdraw(identifiers: [String]) {
        guard Self.available else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
    public func isRefused() async -> Bool {
        guard Self.available else { return false }
        return await Self.readRefusal()
    }
    /// Outside the main actor: macOS answers on a queue of its own.
    private nonisolated static func readRefusal() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { continuation.resume(returning: $0.authorizationStatus == .denied) }
        }
    }
    /// Sound names map to system sounds. `Default` is the system alert sound.
    public func playSound(named name: String) {
        if name == "Default" || NSSound(named: NSSound.Name(name)) == nil { NSSound.beep() } else { NSSound(named: NSSound.Name(name))?.play() }
    }
}

/// Hears the clicks on notifications and hands on what they open.
private final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let open: @MainActor @Sendable (NotificationTarget) -> Void
    init(open: @escaping @MainActor @Sendable (NotificationTarget) -> Void) { self.open = open }
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let target = NotificationTarget(userInfo: response.notification.request.content.userInfo)
        {
            Task { @MainActor [open] in open(target) }
        }
        done()
    }
}

/// Delivers the two presentation actions of rules: Show Notification and Play Sound. Each connection counts once; `RuleNotices` keeps a busy app
/// from filling Notification Center.
@MainActor public final class RuleActionDispatcher {
    private let store: RuleStore
    public var notifier: any UserNotifying
    private lazy var notices = RuleNotices(clock: store.mirror.clock, isWanted: { [weak self] in self?.showsNotification($0) ?? false }) {
        [weak self] title, body, slot, process in
        self?.notifier.post(kind: .ruleNotification, title: title, body: body, slot: slot, target: .history(search: process))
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
    func connectionSeen(id: String, ruleID: String?, process: String, host: String, outcome: String, isIncoming: Bool = false) {
        guard let ruleID, let rule = store.rule(ruleID), seen.insert(id).inserted else { return }
        seenOrder.append(id)
        if seenOrder.count > maximumSeen {
            let drop = seenOrder.prefix(max(1, maximumSeen / 2))
            for old in drop { seen.remove(old) }
            seenOrder.removeFirst(drop.count)
        }
        let n = store.settings.notifications
        if showsNotification(ruleID) {
            notices.connectionSeen(ruleID: ruleID, process: process, host: host, outcome: outcome, isIncoming: isIncoming)
        }
        if rule.playSound == true && n.enablePlaySoundRules && store.isActive(rule) { notifier.playSound(named: n.soundName) }
    }
    private func showsNotification(_ ruleID: String) -> Bool {
        guard let rule = store.rule(ruleID) else { return false }
        return rule.notify == true && store.settings.notifications.enableShowNotificationRules && store.isActive(rule)
    }
}
