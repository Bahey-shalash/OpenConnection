import Foundation
import PolicyCore

/// What a verdict takes the place of, and what it closes.
extension TemporaryVerdictRanking {
    /// The rules that `verdict` takes the place of rather than pile up beside them.
    ///
    /// Those that say the same about the same: for good all of them, with an end only verdicts that cannot outlast it.
    ///
    /// Those that say otherwise. For good: about the same program and place; for a whole program they are the ones the Apps page would replace.
    /// One for every program takes the place only of others for every program. With an end: only verdicts that cannot outlast it, so that what
    /// held before is back when it ends. A block for a whole program also takes what verdicts allowed it at single places and through helpers.
    ///
    /// Rules of a list or a profile, another user's, switched off ones and those that only present are not a verdict's to delete.
    func replaced(by verdict: Rule) -> [Rule] {
        // A rule of one profile takes nothing away that holds in every profile.
        guard verdict.profileID == nil else { return [] }
        let subject = verdict.process.map { self.subject(path(of: $0)) }
        let helper = verdict.helper.map { self.subject(path(of: $0)) }
        // Through the same helper, or neither through one.
        func isThroughTheSame(_ old: Rule) -> Bool { helper.map { $0.isNamed(by: old.helper) } ?? (old.helper == nil) }
        return rules.individual.filter { old in
            guard old.presentation == nil, old.enabled != false, old.groupID == nil, old.profileID == nil,
                old.userID == nil || old.userID == getuid(), subject.map({ $0.isNamed(by: old.process) }) ?? (old.process == nil)
            else { return false }
            let isTimer = old.lifetime != nil && old.id.hasPrefix(TemporaryVerdicts.originPrefix)
            if let end = verdict.lifetime { guard isTimer, Self.ends(old.lifetime, noLaterThan: end) else { return false } }
            if old.action == verdict.action { return isThroughTheSame(old) && Self.saysTheSame(old, verdict, asTimer: isTimer) }
            if verdict.action == .deny, verdict.destination == nil, verdict.helper == nil, isTimer, old.direction != .incoming { return true }
            guard isThroughTheSame(old) else { return false }
            if let place = verdict.destination {
                return old.destination == place && old.direction != .incoming && old.ports == nil && old.transport == nil && old.protocolNumber == nil
            }
            var whole = old
            whole.helper = nil
            return AppStanding.coversWholeApp(whole)
        }
    }
    /// The same program, place and everything else. For good, a rule by signature alone is kept beside one by path: it holds the program in other
    /// folders too. A verdict with an end may have been narrowed to fit under other rules, and is still the same choice made before.
    private static func saysTheSame(_ old: Rule, _ verdict: Rule, asTimer: Bool) -> Bool {
        let isNamedAlike = asTimer || isNoCloser(old.process, than: verdict.process) && isNoCloser(old.helper, than: verdict.helper)
        return isNamedAlike && old.destination == verdict.destination
            && (old.direction == nil || old.direction == verdict.direction || asTimer && verdict.direction == nil)
            && old.ports == nil && old.transport == nil && old.protocolNumber == nil
    }
    private static func isNoCloser(_ old: IdentityPattern?, than new: IdentityPattern?) -> Bool {
        old == new || old?.path != nil || old?.codeIdentifier == nil && old?.teamIdentifier == nil
    }
    /// Whether `old` still holds where the filter cannot check the program's signature, and `new`, which says the same, does not.
    func holdsMore(_ old: Rule, than new: Rule) -> Bool {
        [(old.process, new.process), (old.helper, new.helper)].contains { old, new in
            guard let old, let new, old.codeIdentifier == nil, new.codeIdentifier != nil else { return false }
            return !subject(path(of: old)).isSettled
        } && old.action == new.action
    }
    private static func ends(_ old: Lifetime?, noLaterThan new: Lifetime) -> Bool {
        guard let old, old.kind == new.kind else { return false }
        return old.kind == .untilLogout ? old.token == new.token : (old.deadline ?? .distantFuture) <= (new.deadline ?? .distantPast)
    }

    /// The allow rules that a block for the whole of `subject` brings down from the priority of the block, where the narrower rule would win, as
    /// they are after it. The block is for every place of the app, through helpers too, for this person: what is narrower in
    /// any other way is not this choice's to change. `comingInToo`: a verdict says "blocked", which is also about what comes in; the Apps page
    /// leaves a rule for that direction as it was decided.
    static func closed(_ rules: [Rule], of subject: AppSubject, comingInToo: Bool) -> [Rule] {
        rules.filter {
            $0.action == .allow && $0.presentation == nil && $0.enabled != false && $0.groupID == nil && $0.profileID == nil
                && (comingInToo || $0.direction != .incoming)
                && ($0.userID == nil || $0.userID == getuid()) && ($0.priority ?? RulePriority.regular) >= RulePriority.extraHigh
                && subject.isNamed(by: $0.process)
        }.map { rule in
            var rule = rule
            rule.priority = rule.lifetime == nil ? RulePriority.regular : RulePriority.high
            return rule
        }
    }
}
