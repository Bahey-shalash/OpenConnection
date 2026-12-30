import Accessibility
import Foundation
import Observation

/// Says through VoiceOver what changes without a click: another question in front, and what became of protection. It lives with the model, not in
/// a view, so each change is said once, whatever window is open.
@MainActor final class SpokenNews {
    /// `key` tells one state from the next; `text` is what is said about it, or nothing.
    struct Item: Equatable {
        let key: String
        let text: String?
    }
    private let news: @MainActor () -> [Item]
    private let say: @MainActor (String) -> Void
    private var last: [Item] = []
    private var isStarted = false

    init(news: @escaping @MainActor () -> [Item], say: @escaping @MainActor (String) -> Void = SpokenNews.say) {
        self.news = news
        self.say = say
    }

    /// What is so now is not news. Idempotent.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        last = observed()
    }
    private func observed() -> [Item] {
        withObservationTracking {
            news()
        } onChange: { [weak self] in
            Task { @MainActor in self?.changed() }
        }
    }
    private func changed() {
        let now = observed()
        for (old, new) in zip(last, now) where old.key != new.key { if let text = new.text { say(text) } }
        last = now
    }

    /// Says `text` even while VoiceOver is reading something else.
    static func say(_ text: String) {
        var spoken = AttributedString(text)
        spoken.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(spoken).post()
    }
}

extension AlertQueue {
    /// Changes when another question takes the place of this one, or the question shrinks to its badge.
    var shownKey: String {
        switch nextKind {
        case .connection: isMinimized ? "badge" : "question:" + (current?.id.uuidString ?? "")
        case .general: "message:" + (currentGeneral.map { "\($0.id)" } ?? "")
        case .newNetwork: "network"
        case nil: "none"
        }
    }
    /// The question in front, as VoiceOver says it.
    var spoken: SpokenNews.Item {
        let text: String? =
            switch nextKind {
            case .connection: isMinimized ? nil : current.map(AlertRuleBuilder.summary)
            case .general: currentGeneral.map { $0.title + " " + $0.message }
            case .newNetwork: tr("A New Network")
            case nil: nil
            }
        return SpokenNews.Item(key: shownKey, text: text)
    }
}
