import Foundation

/// Rows 1 and 20: the hide, notify and sound matchers. Every matching rule counts; there is no winner.
/// Legacy flags on filter rules behave like separate rules with the same criteria and no condition.
struct PresentationMatcher {
    struct Matches {
        var hide: [String]
        var notify: [String]
        var sound: [String]
        var matched: Set<String> { Set(hide).union(notify).union(sound) }
    }

    let matcher: RuleMatcher

    /// The presentation rules that match `flow` under any of its names, for the filter's final `action`.
    func matches(_ flow: Flow, names: [String?], action: Action, lifetime: LifetimeFacts) -> Matches {
        var hide = Set<String>()
        var notify = Set<String>()
        var sound = Set<String>()
        for position in matcher.compiled.index.presenting {
            let rule = matcher.compiled.policy.rules[position]
            let entries = Self.entries(rule)
            guard matcher.isEnabled(rule, for: flow, lifetime: lifetime),
                matcher.identityMatches(rule, flow, ignoringTrust: false), names.contains(where: { matcher.destinationMatches(rule, flow, name: $0) })
            else { continue }
            for (kind, condition) in entries {
                switch kind {
                case .hideFromMonitor: hide.insert(rule.id)
                case .notify, .playSound:
                    let fires: Bool
                    switch condition {
                    case .always: fires = true
                    case .allowedOnly: fires = action == .allow
                    case .deniedOnly: fires = action == .deny
                    }
                    if fires { if kind == .notify { notify.insert(rule.id) } else { sound.insert(rule.id) } }
                }
            }
        }
        return Matches(hide: hide.sorted(), notify: notify.sorted(), sound: sound.sorted())
    }

    /// Whether a rule presents anything, for `RuleIndex.presenting`.
    static func presents(_ rule: Rule) -> Bool { !entries(rule).isEmpty }

    /// What a rule presents: its own presentation kind, or one entry per legacy flag.
    private static func entries(_ rule: Rule) -> [(PresentationKind, NotificationCondition)] {
        if let kind = rule.presentation { return [(kind, rule.notificationCondition ?? .always)] }
        var entries: [(PresentationKind, NotificationCondition)] = []
        if rule.hideFromMonitor == true { entries.append((.hideFromMonitor, .always)) }
        if rule.notify == true { entries.append((.notify, .always)) }
        if rule.playSound == true { entries.append((.playSound, .always)) }
        return entries
    }
}
