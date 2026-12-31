import Foundation
import PolicyCore

/// What was just answered. It stands beside the next question, so that the person sees what their click did and can still change their mind.
/// What it shows follows the rule the answer saved, so a change, and taking that change back, show by themselves.
public struct AlertReceipt: Equatable, Sendable {
    public let app: String
    public let processPath: String
    public let place: String
    /// The answer as it was given.
    let answered: Action
    /// The rule the answer saved, or nil for an answer that counted once.
    let ruleID: String?
    /// False for "Block This App", which is not to be turned into an "allow everything" by one click.
    let reversible: Bool
    /// Why the answer left no rule although it was to, or nil.
    var unsaved: String?

    /// The saved rule, while it is there.
    @MainActor func rule(in repository: RuleRepository) -> Rule? { ruleID.flatMap(repository.rule) }
    @MainActor func action(in repository: RuleRepository) -> Action { rule(in: repository)?.action ?? answered }
    @MainActor func canReverse(in repository: RuleRepository) -> Bool { reversible && rule(in: repository) != nil }

    /// Turns the rule into its opposite: from now on the app is allowed, or blocked, there.
    @MainActor func reverse(in repository: RuleRepository, history: ChangeHistory) throws {
        guard reversible, var rule = rule(in: repository) else { return }
        rule.action = rule.action == .allow ? .deny : .allow
        try history.perform(tr("Change Answer")) { try repository.update(rule) }
    }
    /// Takes the rule away, so that the app asks again the next time.
    @MainActor func forget(in repository: RuleRepository, history: ChangeHistory) throws {
        guard let rule = rule(in: repository) else { return }
        try history.perform(tr("Forget Answer"), saying: tr("Answer forgotten. You are asked again next time.")) {
            try repository.delete(ruleIDs: [rule.id])
        }
    }
}
