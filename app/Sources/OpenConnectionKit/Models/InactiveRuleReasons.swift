import Foundation
import PolicyCore

/// Why a rule is not active, in the order `RuleActivity` checks (BUG-CFG-03). Every reason the engine's predicates give has a text here.
@MainActor enum InactiveRuleReasons {
    static func reasons(for rule: Rule, in repository: RuleRepository) -> [String] { repository.inactiveReasons(of: rule).map(text) }
    private static func text(_ reason: RuleActivity.InactiveReason) -> String {
        switch reason {
        case .filterOff: tr("the network filter is off")
        case .ruleDisabled: tr("the rule is disabled")
        case .groupDisabled: tr("its group is disabled")
        case .groupOffInActiveProfile: tr("its group is switched off in the active profile")
        case .profileNotActive: tr("its profile is not active")
        case .expired: tr("it has expired")
        }
    }
    static func sentence(for rule: Rule, in repository: RuleRepository) -> String {
        let list = reasons(for: rule, in: repository)
        return list.isEmpty ? tr("Inactive.") : String(format: tr("Inactive because %@."), list.joined(separator: ", "))
    }
}
