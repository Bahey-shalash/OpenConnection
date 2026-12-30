@testable import OpenConnectionKit

/// A notifier that keeps what it was asked to post and play.
@MainActor final class RecordingNotifier: UserNotifying {
    private(set) var posted: [(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?)] = []
    private(set) var sounds: [String] = []
    init() {}
    func post(kind: NotificationKind, title: String, body: String, slot: NotificationSlot?) { posted.append((kind, title, body, slot)) }
    func playSound(named name: String) { sounds.append(name) }
}
