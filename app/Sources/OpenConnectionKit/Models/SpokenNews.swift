import AppKit
import Clocks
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
        // In one breath: each announcement cuts off the one before.
        let texts = zip(last, now).compactMap { old, new in old.key == new.key ? nil : new.text }
        last = now
        if !texts.isEmpty { say(Self.sentences(texts)) }
    }

    /// "Mail wants to connect. Automatically blocked in 25 seconds." One alone stays as it is.
    static func sentences(_ texts: [String]) -> String {
        texts.enumerated().map { i, text in i == texts.count - 1 || text.last.map(".!?".contains) == true ? text : text + "." }.joined(separator: " ")
    }
    /// Says `text` once VoiceOver has read what was pressed.
    static func say(_ text: String) { Announcer.shared.say(text) }
    /// Says `text` even while VoiceOver is reading something else: a line the arrow keys have come to.
    static func sayAtOnce(_ text: String) {
        guard let app = NSApp else { return }
        // Posted for the application: SwiftUI's own announcement was heard from the question's window only, not from the main window or a sheet.
        NSAccessibility.post(
            element: app, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// Holds news back for a moment. The press that brought it about is read as well ("Block, button"), and what is said at the same time is lost.
/// What comes together is said in one breath, because each announcement cuts off the one before.
@MainActor final class Announcer {
    static let shared = Announcer(clock: SystemClock(), post: SpokenNews.sayAtOnce)
    static let pause: TimeInterval = 0.5
    private let clock: any WallClock
    private let post: @MainActor (String) -> Void
    private var waiting: [String] = []

    init(clock: any WallClock, post: @escaping @MainActor (String) -> Void) {
        self.clock = clock
        self.post = post
    }
    func say(_ text: String) {
        waiting.append(text)
        guard waiting.count == 1 else { return }
        Task {
            try? await clock.sleep(for: Self.pause)
            post(SpokenNews.sentences(waiting))
            waiting = []
        }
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
    /// The question in front, as VoiceOver says it. Shrunk to the badge, how many wait is all there is to see, and to say.
    var spoken: SpokenNews.Item {
        if nextKind == .connection, isMinimized {
            return SpokenNews.Item(key: "\(shownKey):\(pending.count)", text: AlertPresentation.pendingBadgeLabel(count: pending.count))
        }
        let text: String? =
            switch nextKind {
            case .connection: current.map(AlertRuleBuilder.summary)
            case .general: currentGeneral.map { SpokenNews.sentences([$0.title, $0.message]) }
            case .newNetwork: tr("A New Network")
            case nil: nil
            }
        return SpokenNews.Item(key: shownKey, text: text)
    }
}

extension NetworkFollower {
    /// `front` with the name of the network and what is asked about it, when it is the question about a new network.
    func naming(_ front: SpokenNews.Item) -> SpokenNews.Item {
        front.key == "network" ? SpokenNews.Item(key: front.key, text: sentence) : front
    }
    var sentence: String {
        SpokenNews.sentences([tr("A New Network"), SettingsText.networkTitle(question), questionText])
    }
}

extension AlertCoordinator {
    /// The question in front with what is unusual about it, and that an answer is given for the person when they give none. The seconds that
    /// pass are not news.
    var spokenQuestion: SpokenNews.Item {
        let front = queue.spoken
        guard !queue.isMinimized, queue.nextKind == .connection, let request = queue.current else { return front }
        return SpokenNews.Item(key: front.key, text: sentence(for: request))
    }
    func sentence(for request: AlertRequest) -> String {
        var texts = [AlertRuleBuilder.summary(for: request)]
        if cancellation.isTerminated(request) { texts.append(tr("This app has quit.")) }
        if let issue = request.signatureIssue { texts.append(issue.headline) }
        texts += [AlertPresentation.lateNotice(for: request)].compactMap(\.self) + AlertPresentation.warnings(for: request)
        if let seconds = countdown.remainingSeconds {
            let action = AlertPresentation.automaticAction(for: request, configured: context.settings().timeoutAction)
            texts.append(AlertPresentation.countdownText(action, seconds: seconds))
        }
        return SpokenNews.sentences(texts)
    }
    /// What the last answer did, given by the person or by the countdown.
    var spokenAnswer: SpokenNews.Item {
        let text = receipt.map { receipt in
            let answer = (receipt.answered == .allow ? tr("Allowed") : tr("Blocked")) + " " + receipt.app + ", " + receipt.place
            return receipt.unsaved.map { answer + ". " + $0 } ?? answer
        }
        return SpokenNews.Item(key: "\(answersGiven)", text: text)
    }
}
