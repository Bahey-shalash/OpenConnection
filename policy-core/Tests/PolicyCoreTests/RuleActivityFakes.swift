import Foundation

@testable import PolicyCore

extension RuleActivity {
    /// Whether `rule` is in effect: no reason in `inactiveReasons`.
    static func isActive(_ rule: Rule, groups: [RuleGroup], filterEnabled: Bool = true, activeProfileID: String?, at now: Date) -> Bool {
        inactiveReasons(of: rule, groups: groups, filterEnabled: filterEnabled, activeProfileID: activeProfileID, at: now).isEmpty
    }
}
