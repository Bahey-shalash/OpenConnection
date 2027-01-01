import Foundation
import PolicyCore

/// What the monitor's rows and log do to the rules.
@MainActor @Observable public final class MonitorActions {
    private let verdicts: TemporaryVerdicts
    private let monitor: MonitorScreenModel
    private let repository: RuleRepository
    private let history: ChangeHistory
    private let apps: AppsScreenModel
    /// The rules made from a row, so that the row shows the new verdict at once, and not only after the next connection.
    private var given: [String: (rule: String, action: Action)] = [:]

    init(
        verdicts: TemporaryVerdicts, monitor: MonitorScreenModel, repository: RuleRepository, history: ChangeHistory,
        apps: AppsScreenModel
    ) {
        self.verdicts = verdicts
        self.monitor = monitor
        self.repository = repository
        self.history = history
        self.apps = apps
    }

    /// The verdict a person gave this row, while its rule is there.
    public func verdict(for row: MonitorRow) -> Action? {
        guard let given = given[row.id], repository.rule(given.rule) != nil else { return nil }
        return given.action
    }

    /// The row was allowed or blocked from a menu: what was made is its verdict, if it holds.
    public func remember(_ action: Action, for row: MonitorRow) {
        if let id = verdicts.made, repository.rule(id)?.action == action { given[row.id] = (id, action) }
    }

    public func apply(_ action: Action, to row: MonitorRow, for duration: VerdictDuration) {
        var target = row
        var what = row.title
        if let server = row.server {
            target = MonitorRow(id: row.id, level: server.level, title: server.title)
            target.flowIDs = row.flowIDs
            target.via = row.via
            target.program = row.program
            what += " → " + server.title
        }
        let said = Self.said(action, what, duration)
        let made = history.perform(Self.name(action), saying: said) {
            verdicts.apply(action: action, row: target, in: monitor, duration: duration)
        }
        // A rule that another one overrules is saved all the same. The strip must not say the opposite of the warning.
        if !made, history.said?.text == said { history.hush() }
        if made { remember(action, for: row) }
    }
    /// Blocks what was dropped on Blocking: sites for every app, and apps altogether.
    public func block(_ items: [Carried]) {
        blockForEveryApp(items.flatMap(\.sites))
        let dropped = items.compactMap(\.app)
        let programs = dropped.compactMap(AppsScreenModel.program)
        // One that cannot be blocked is named, also beside others that are.
        let refused = dropped.filter { AppsScreenModel.program(of: $0) == nil }.map(AppsScreenModel.notAnApp).joined(separator: " ")
        guard let first = programs.first else {
            if !refused.isEmpty { history.say(refused) }
            return
        }
        do {
            let text = programs.count == 1 ? Self.said(.deny, AppName.of(first), .permanent) : tr("%lld apps are blocked from now on", count: programs.count)
            try history.perform(Self.name(.deny), saying: refused.isEmpty ? text : text + ". " + refused) { try apps.block(programs) }
        } catch { history.say(errorText(error)) }
    }
    /// Puts sites on the person's own list, which holds for every app.
    public func blockForEveryApp(_ dropped: [String]) {
        let sites = Set(dropped.map { SiteEntry.toBlock($0.lowercased()) }).sorted()
        guard let first = sites.first else { return }
        do {
            let text = sites.count == 1 ? tr("%@ is blocked for every app", first) : tr("%lld sites are blocked for every app", count: sites.count)
            let said = repository.saying(text, blocking: sites)
            var problem: String?
            try history.perform(Self.name(.deny), saying: said) {
                for site in sites where !verdicts.isBlockedForEveryApp(try repository.blockSite(site)) { problem = verdicts.lastError }
            }
            // An app that a rule still lets through is named; the strip must not say the opposite.
            if let problem {
                verdicts.lastError = problem
                if history.said?.text == said { history.hush() }
            } else if history.said?.text != said {
                // Answered also when everything was that way already.
                history.say(said)
            }
        } catch { verdicts.lastError = errorText(error) }
    }
    private static func name(_ action: Action) -> String { action == .allow ? tr("Allow") : tr("Block") }
    static func said(_ action: Action, _ what: String, _ duration: VerdictDuration) -> String {
        switch (action, duration) {
        case (.allow, .fiveMinutes): tr("%@ is allowed for 5 minutes", what)
        case (.allow, .untilLogout): tr("%@ is allowed until you log out", what)
        case (.allow, .permanent): tr("%@ is allowed from now on", what)
        case (_, .fiveMinutes): tr("%@ is blocked for 5 minutes", what)
        case (_, .untilLogout): tr("%@ is blocked until you log out", what)
        case (_, .permanent): tr("%@ is blocked from now on", what)
        }
    }
}
