@testable import OpenConnectionKit

/// A notifier that keeps what it was asked to post, play and take away.
@MainActor final class RecordingNotifier: UserNotifying {
    private(set) var posted: [(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?)] = []
    private(set) var targets: [NotificationTarget?] = []
    private(set) var sounds: [String] = []
    private(set) var withdrawn: [String] = []
    var onClick: (@MainActor (NotificationTarget) -> Void)?
    var refused = false
    init() {}
    func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?, target: NotificationTarget?) {
        posted.append((kind, title, body, slot))
        targets.append(target)
    }
    func playSound(named name: String) { sounds.append(name) }
    func withdraw(identifiers: [String]) { withdrawn += identifiers }
    func isRefused() async -> Bool { refused }
}
