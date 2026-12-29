import Foundation
import PolicyCore

/// What the monitor's rows and log do to the rules: a verdict, then the simulation catches up.
@MainActor @Observable public final class MonitorActions {
    private let verdicts: TemporaryVerdicts
    private let simulation: Simulation
    private let monitor: MonitorScreenModel
    private let repository: RuleRepository
    private let history: ChangeHistory
    /// The rules made from a row, so that the row shows the new verdict at once, and not only after the next connection.
    private var given: [String: (rule: String, action: Action)] = [:]

    init(verdicts: TemporaryVerdicts, simulation: Simulation, monitor: MonitorScreenModel, repository: RuleRepository, history: ChangeHistory) {
        self.verdicts = verdicts
        self.simulation = simulation
        self.monitor = monitor
        self.repository = repository
        self.history = history
    }

    /// The verdict a person gave this row, while its rule is there.
    public func verdict(for row: MonitorRow) -> Action? {
        guard let given = given[row.id], repository.rule(given.rule) != nil else { return nil }
        return given.action
    }

    public func apply(_ action: Action, to row: MonitorRow, for duration: VerdictDuration) {
        let made = history.perform(Self.name(action), saying: Self.said(action, row.title, duration)) {
            verdicts.apply(action: action, row: row, in: monitor, duration: duration)
        }
        if made, let rule = repository.rules.last { given[row.id] = (rule.id, action) }
        simulation.refresh()
    }
    public func allowTemporarily(_ connection: MonitorConnection) {
        history.perform(Self.name(.allow), saying: Self.said(.allow, connection.displayHost, .fiveMinutes)) {
            _ = verdicts.allowBlocked(connection, duration: .fiveMinutes)
        }
        simulation.refresh()
    }
    /// Puts sites on the person's own list, which holds for every app.
    public func blockForEveryApp(_ sites: [String]) {
        guard let first = sites.first else { return }
        do {
            let text = sites.count == 1 ? tr("%@ is blocked for every app", first) : tr("%lld sites are blocked for every app", count: sites.count)
            try history.perform(Self.name(.deny), saying: text) { for site in sites { try repository.blockSite(site) } }
            simulation.refresh()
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
