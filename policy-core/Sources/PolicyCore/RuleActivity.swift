import Foundation

/// Whether a rule is in effect right now and, when it is not, why. The facts a rule's switches, group, profile and date decide, outside
/// any one flow: the engine's matcher asks the same predicates per flow, and the app asks this type for its "Active" filter, the
/// notification and sound gates and the editor's "Inactive because ..." line (SRP-MDL-05, SRP-CFG-06).
public enum RuleActivity {
    /// Every reason a rule is not in effect, in the order they are checked.
    public enum InactiveReason: Equatable, Sendable {
        case filterOff, ruleDisabled, groupDisabled, groupOffInActiveProfile, profileNotActive, expired
    }

    /// The reasons `rule` is not in effect. Empty means it is.
    /// - Parameter groups: the policy's groups; a rule whose group is not listed counts as not being in one.
    /// - Parameter filterEnabled: the network filter's master switch (`Policy.filterEnabled`, nil meaning on).
    /// - Parameter activeProfileID: the profile in force, nil when none.
    /// - Parameter now: the clock to judge a date lifetime against. A lifetime bound to a process, login session or boot is not judged:
    ///   the facts it names are not known here, so it counts as live, as an allow does for a DNS query.
    public static func inactiveReasons(
        of rule: Rule, groups: [RuleGroup], filterEnabled: Bool = true, activeProfileID: String?, at now: Date
    ) -> [InactiveReason] {
        var reasons: [InactiveReason] = []
        if !filterEnabled { reasons.append(.filterOff) }
        if !isRuleOn(rule) { reasons.append(.ruleDisabled) }
        if let id = rule.groupID, let group = groups.first(where: { $0.id == id }) {
            if !isGroupOn(group) {
                reasons.append(.groupDisabled)
            } else if group.isDisabled(inProfile: activeProfileID) {
                reasons.append(.groupOffInActiveProfile)
            }
        }
        if !isInProfile(rule, activeProfileID) { reasons.append(.profileNotActive) }
        if rule.lifetime?.hasExpired(at: now) == true { reasons.append(.expired) }
        return reasons
    }

    // MARK: The predicates the matcher shares

    static func isRuleOn(_ rule: Rule) -> Bool { rule.enabled != false }
    static func isGroupOn(_ group: RuleGroup?) -> Bool { group?.enabled ?? true }
    /// The rule and its group are switched on.
    static func isSwitchedOn(_ rule: Rule, group: RuleGroup?) -> Bool { isRuleOn(rule) && isGroupOn(group) }
    /// A rule with a profile applies only while that profile is the one in force.
    static func isInProfile(_ rule: Rule, _ profileID: String?) -> Bool { rule.profileID == nil || rule.profileID == profileID }
}

extension RuleGroup {
    /// Whether the group is switched off while `profileID` is in force (`disabledInProfiles`). False when no profile is.
    func isDisabled(inProfile profileID: String?) -> Bool { profileID.map { disabledInProfiles?.contains($0) == true } ?? false }

    /// The group with only the exceptions that hold while `profileID` is in force, no longer bound to a profile.
    func resolvingExceptions(inProfile profileID: String?) -> RuleGroup {
        guard let exceptions else { return self }
        var resolved = self
        resolved.exceptions = exceptions.filter { $0.holds(inProfile: profileID) }.map { exception in
            var unbound = exception
            unbound.profiles = nil
            return unbound
        }
        return resolved
    }
}
