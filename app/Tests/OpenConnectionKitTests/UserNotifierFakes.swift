@testable import OpenConnectionKit

/// A notifier that keeps what it was asked to post and play.
@MainActor final class RecordingNotifier: UserNotifying {
    private(set) var posted: [(kind: NotificationKind, title: String, body: String)] = []
    private(set) var sounds: [String] = []
    init() {}
    func post(kind: NotificationKind, title: String, body: String) { posted.append((kind, title, body)) }
    func playSound(named name: String) { sounds.append(name) }
}
