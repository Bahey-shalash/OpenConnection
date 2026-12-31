import Clocks
import Foundation

/// The notifications of rules that show one, a rule and an app at a time. A busy app makes hundreds of connections a minute: the first is said at
/// once, the ones after it are counted and said together, a minute later at the earliest, in the place of the notice before. Nothing is scheduled
/// while there is nothing to say.
@MainActor final class RuleNotices {
    /// How long a notice stands before the next one about the same rule and app.
    static let interval: TimeInterval = 60

    private struct Subject: Hashable {
        let ruleID: String
        let process: String
    }
    private struct Notice {
        /// In uptime.
        var saidAt: TimeInterval
        /// Seen since, and not said yet.
        var waiting = 0
        var last = (host: "", isIncoming: false)
    }
    private var notices: [Subject: Notice] = [:]
    private let clock: any WallClock
    private let post: @MainActor (_ title: String, _ body: String, _ slot: NotificationSlot, _ process: String) -> Void
    /// Whether the rule still shows notifications when its count is due.
    private let isWanted: @MainActor (_ ruleID: String) -> Bool

    init(
        clock: any WallClock, isWanted: @escaping @MainActor (_ ruleID: String) -> Bool,
        post: @escaping @MainActor (_ title: String, _ body: String, _ slot: NotificationSlot, _ process: String) -> Void
    ) {
        self.clock = clock
        self.isWanted = isWanted
        self.post = post
    }

    func connectionSeen(ruleID: String, process: String, host: String, outcome: String, isIncoming: Bool = false) {
        let subject = Subject(ruleID: ruleID, process: process)
        if let last = notices[subject], clock.uptime() - last.saidAt < Self.interval || last.waiting > 0 {
            notices[subject]?.waiting += 1
            notices[subject]?.last = (host, isIncoming)
            if last.waiting == 0 { sayLater(subject, at: last.saidAt + Self.interval) }
            return
        }
        // What was said a minute ago or longer has nothing to keep back any more.
        notices = notices.filter { $0.value.waiting > 0 || clock.uptime() - $0.value.saidAt < Self.interval }
        let said = isIncoming ? tr("%@ ← %@ was %@.", process, host, tr(outcome)) : tr("%@ → %@ was %@.", process, host, tr(outcome))
        say(said, about: subject)
    }

    private func say(_ body: String, about subject: Subject) {
        notices[subject] = Notice(saidAt: clock.uptime())
        // The same rule in the same stack, and a later count over the earlier one.
        let slot = NotificationSlot(identifier: "\(subject.ruleID)|\(subject.process)", thread: subject.ruleID)
        post(tr("Rule matched"), body, slot, subject.process)
    }
    private func sayLater(_ subject: Subject, at due: TimeInterval) {
        Task { [weak self, clock] in
            guard (try? await clock.sleep(untilUptime: due)) != nil else { return }
            self?.sayCount(subject)
        }
    }
    private func sayCount(_ subject: Subject) {
        guard let notice = notices[subject], notice.waiting > 0 else { return }
        guard isWanted(subject.ruleID) else {
            notices[subject] = nil
            return
        }
        let (count, app, host) = (notice.waiting, subject.process, notice.last.host)
        let said =
            notice.last.isIncoming
            ? tr("%lld more connections by %@, the last one from %@.", count: count, app, host)
            : tr("%lld more connections by %@, the last one to %@.", count: count, app, host)
        say(said, about: subject)
    }
}
