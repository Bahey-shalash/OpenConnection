import Foundation
import PolicyCore
import PolicyWire
import TrafficStats

/// The pure edits of a configuration (SRP-SVC-03): what one change's operations make of it, a subscription's group replacement,
/// which rules an edit removed, what a client sees without the blocklists, and the rule an answer to a prompt stores. Nothing
/// here saves, authorizes or applies; `ConfigurationService` does that around these.
enum ConfigurationEdits {
    /// The configuration and active profile after `operations`, and whether anything but the active profile changed (and so must
    /// be saved). Fails on the first invalid operation; nothing is half applied, since the caller keeps its own copy.
    static func applying(_ operations: [ConfigurationOperation], to configuration: Configuration, active: String?) throws
        -> (configuration: Configuration, active: String?, persist: Bool)
    {
        var candidate = configuration
        var active = active
        var persist = false
        // Deletions in a row are made at once: each on its own would go through every rule, and a client sends thousands of them.
        var deleted: Set<String> = []
        func delete() throws {
            guard !deleted.isEmpty else { return }
            let before = candidate.policy.rules.count
            candidate.policy.rules.removeRules(withIDs: deleted)
            guard before - candidate.policy.rules.count == deleted.count else { throw ServiceError.invalidConfiguration("Unknown rule") }
            deleted = []
        }
        for operation in operations {
            if case .deleteRule(let id) = operation {
                guard deleted.insert(id).inserted else { throw ServiceError.invalidConfiguration("Unknown rule") }
                persist = true
                continue
            }
            try delete()
            if case .setActiveProfile = operation {} else { persist = true }
            try mutate(&candidate, &active, operation)
        }
        try delete()
        if let id = active, !candidate.profiles.contains(where: { $0.id == id }) { throw ServiceError.invalidConfiguration("Unknown profile") }
        try PolicyValidator.validateNewIDs(of: candidate.policy.rules, besides: configuration.policy.rules)
        return (candidate, active, persist)
    }

    /// A list that was left out of memory has no entries here, and the first one it gets takes the place of the whole list on the disk. So it is
    /// replaced as a whole or left alone.
    static func checkPausedLists(
        _ paused: [String], stayWholeAfter operations: [ConfigurationOperation], in edited: Configuration
    ) throws {
        var waiting = Set(paused).intersection(edited.policy.rules.countsByGroup.keys)
        for operation in operations where !waiting.isEmpty {
            switch operation {
            case .replaceNameList(let group, _): waiting.remove(group.id)
            case .replaceConfiguration: waiting = []
            default: break
            }
        }
        guard waiting.isEmpty else {
            throw ServiceError.invalidConfiguration("This blocklist is off until it is updated or the Mac restarts. Until then nothing can be added to it")
        }
    }

    /// The configuration with the rules of one group replaced, for subscription updates. An existing group keeps its own flags; a
    /// missing one is created from `creating`. A rule that is switched off stays off when the same rule ID comes back. With `base`, the
    /// group as it was when the new rules were worked out from it, that holds for a switch changed since, in either direction; one still
    /// as it was there is the caller's to set, so that a publisher can switch its own rule on again.
    static func replacingGroupRules(
        of groupID: String, with rules: some Sequence<Rule>, creating group: RuleGroup?, since base: RuleList? = nil,
        in configuration: Configuration
    ) throws -> Configuration {
        var candidate = configuration
        var groups = candidate.policy.groups ?? []
        if !groups.contains(where: { $0.id == groupID }) {
            guard let group, group.id == groupID else { throw ServiceError.invalidConfiguration("Unknown group") }
            groups.append(group)
        }
        candidate.policy.groups = groups
        var replacement = RuleList(rules, inGroup: groupID)
        let current = candidate.policy.rules.rules(inGroup: groupID)
        let off = current.switchedOffIDs
        let wasOff = base?.switchedOffIDs ?? []
        replacement.switchOff(off.subtracting(wasOff))
        let switchedOn = wasOff.subtracting(off)
        // Only what is still there: every entry of a long list makes a rule here, so it is asked for when something was switched on.
        if !switchedOn.isEmpty { replacement.setEnabled(true, of: switchedOn.intersection(current.map(\.id))) }
        candidate.policy.rules.removeRules(inGroup: groupID)
        candidate.policy.rules.append(replacement)
        try PolicyValidator.validateNewIDs(of: rules, besides: configuration.policy.rules)
        return candidate
    }

    /// The IDs of the rules whose lifetime is over for good: the date has passed, the program has ended, or the Mac was restarted since.
    /// - Parameter sameBoot: whether the service has already cleaned up in this boot. After a restart every login session is over, and the
    ///   check cannot be left to the matcher: macOS counts session numbers from the start again, so a rule for the old session would
    ///   apply to the new one.
    static func endedRuleIDs(in policy: Policy, at now: Date, bootID: String, sameBoot: Bool, hasEnded: (String) -> Bool) -> Set<String> {
        var answers: [String: Bool] = [:]
        func processHasEnded(_ token: String) -> Bool {
            if let known = answers[token] { return known }
            let ended = hasEnded(token)
            answers[token] = ended
            return ended
        }
        return Set(
            policy.rules.individual.filter { rule in
                guard let lifetime = rule.lifetime else { return false }
                switch lifetime.kind.tokenBinding {
                case nil: return lifetime.hasExpired(at: now)
                case .boot: return lifetime.token != bootID
                case .loginSession: return !sameBoot || lifetime.token == LoginSessionRules.ended
                case .processInstance: return !sameBoot || lifetime.token.map(processHasEnded) ?? true
                }
            }.map(\.id))
    }

    static func removedRuleIDs(from old: Configuration, to new: Configuration) -> [String] { old.policy.rules.ids(missingIn: new.policy.rules) }

    /// The configuration without the rules of blocklist groups, and how many each group lost, for a client that asked without them.
    static func withoutBlocklistRules(_ configuration: Configuration) -> (configuration: Configuration, omitted: [String: Int]) {
        var shown = configuration
        let blocklists = Set((configuration.policy.groups ?? []).filter(\.isBlocklist).map(\.id))
        let omitted = configuration.policy.rules.countsByGroup.filter { blocklists.contains($0.key) }
        for id in omitted.keys { shown.policy.rules.removeRules(inGroup: id) }
        return (shown, omitted)
    }

    /// The rule a reply to `prompt` stores, and whether it is stored at all (a `once` lifetime is not). A lifetime bound to a
    /// process, a login session or the boot gets its token from the service's own view of the prompted flow, never from the caller.
    static func replyRule(_ rule: Rule, for prompt: Prompt, action: Action) throws -> (rule: Rule, store: Bool) {
        guard rule.action == action else { throw ServiceError.invalidConfiguration("Rule action must match the reply") }
        var rule = rule
        if rule.id.isEmpty { rule.id = "prompt-\(UUID().uuidString.lowercased())" }
        guard let lifetime = rule.lifetime else { return (rule, true) }
        if let binding = lifetime.kind.tokenBinding {
            let expected: String? =
                switch binding {
                case .processInstance: prompt.flow.process.instanceID
                case .loginSession: prompt.flow.loginSessionID
                case .boot: prompt.flow.bootID
                }
            guard let expected, lifetime.token == nil || lifetime.token == expected else {
                throw ServiceError.invalidConfiguration("Lifetime token does not belong to this connection")
            }
            rule.lifetime?.token = expected
        }
        return (rule, lifetime.kind != .once)
    }

    /// The rules to store for a reply's rule: a block that names the asking programs by their signatures alone holds by their paths as well.
    static func rules(for rule: Rule, answering flow: Flow) -> [Rule] {
        func path(_ process: ProcessIdentity?, _ name: IdentityPattern?) -> String? {
            process?.codeIdentifier == name?.codeIdentifier && process?.teamIdentifier == name?.teamIdentifier ? process?.path : nil
        }
        return RulePair.rules(for: rule, path: path(flow.process, rule.process), helperPath: path(flow.helper, rule.helper))
    }

    /// The configuration with a reply's rule added. Its ID must be new.
    static func adding(_ rule: Rule, to configuration: Configuration) throws -> Configuration {
        guard configuration.policy.rules.position(ofID: rule.id) == nil else {
            throw ServiceError.invalidConfiguration("A rule with this ID already exists")
        }
        try PolicyValidator.validateNewIDs(of: [rule], besides: [])
        var candidate = configuration
        candidate.policy.rules.append(rule)
        return candidate
    }

    /// The allows that name one of `paths` as macOS ran it from another folder. One for a developer's signed program is not among them: it follows
    /// the program.
    static func allows(forEarlierFoldersOf paths: Set<String>, in rules: RuleList) -> [Rule] {
        func isOutlived(_ pattern: IdentityPattern?) -> Bool {
            guard let pattern, let path = pattern.path, pattern.teamIdentifier == nil || pattern.codeIdentifier == nil else { return false }
            return paths.contains { $0 != path && StablePathKey.isSameProgram(path, $0) }
        }
        return rules.individual.filter { $0.action == .allow && (isOutlived($0.process) || isOutlived($0.helper)) }
    }

    /// The deny rule of "Deny Any Connection" after an application change: the changed program, for this user unless a writer
    /// or the service asks.
    static func identityDenyRule(for change: IdentityChange, as actor: ConfigurationActor) throws -> Rule {
        guard let subject = change.subjects.first else { throw ServiceError.invalidConfiguration("The prompt has no changed program") }
        var rule = Rule(id: "identity-deny-\(UUID().uuidString.lowercased())", action: .deny, priority: 2)
        rule.notes = "Deny Any Connection after an application change"
        let pattern = IdentityPattern(path: subject.path)
        if subject.role == .process { rule.process = pattern } else { rule.helper = pattern }
        if actor.standing == .user { rule.userID = actor.userID }
        return rule
    }

    /// The allows that a block of the whole program would not win over, one rank lower. Such a rule keeps a single place of the program open.
    static func placesToClose(of program: ProcessIdentity, as role: IdentityRole, in rules: RuleList) -> [Rule] {
        rules.individual.filter { rule in
            guard rule.action == .allow, rule.presentation == nil, (rule.priority ?? RulePriority.regular) >= RulePriority.extraHigh,
                let pattern = role == .process ? rule.process : rule.helper, pattern.path != nil || pattern.codeIdentifier != nil
            else { return false }
            return pattern.path.map { StablePathKey.isSameProgram($0, program.path) } != false
                && pattern.codeIdentifier.map { $0 == program.codeIdentifier } != false
                && pattern.teamIdentifier.map { $0 == program.teamIdentifier } != false
        }.map { rule in
            var rule = rule
            rule.priority = rule.lifetime == nil ? RulePriority.regular : RulePriority.high
            return rule
        }
    }

    /// The configuration with `group` stored as it is given and `names` as its entries. A name the user switched off stays off.
    private static func replacing(_ group: RuleGroup, names: [String], in configuration: Configuration) throws -> Configuration {
        guard group.isBlocklist, !group.id.isEmpty else { throw ServiceError.invalidConfiguration("Only a blocklist holds a list of names") }
        // An empty list would switch the protection off without saying so; `deleteGroup` says it.
        guard !names.isEmpty else { throw ServiceError.invalidConfiguration("The list is empty") }
        // In the spelling the rules are made of: "CO.UK" blocks as much as "co.uk".
        let suffixes = names.filter { name in
            PublicSuffixList.bundled?.isPublicSuffix(HostnameNormalizer.aceName(name, trailingDot: .stripOne) ?? name) == true
        }
        guard suffixes.isEmpty else {
            throw ServiceError.invalidConfiguration("These would block every site under them: " + suffixes.prefix(5).joined(separator: ", "))
        }
        var candidate = configuration
        upsert(group, in: &candidate)
        return try replacingGroupRules(of: group.id, with: BlocklistParser.rules(for: names, groupID: group.id), creating: nil, in: candidate)
    }

    private static func upsert(_ group: RuleGroup, in configuration: inout Configuration) {
        var groups = configuration.policy.groups ?? []
        if let index = groups.firstIndex(where: { $0.id == group.id }) { groups[index] = group } else { groups.append(group) }
        configuration.policy.groups = groups
    }

    private static func mutate(_ configuration: inout Configuration, _ active: inout String?, _ operation: ConfigurationOperation) throws {
        switch operation {
        case .upsertRule(let rule):
            guard !rule.id.isEmpty else { throw ServiceError.invalidConfiguration("Rule ID is empty") }
            if let index = configuration.policy.rules.position(ofID: rule.id) {
                configuration.policy.rules[index] = rule
            } else {
                configuration.policy.rules.append(rule)
            }
        case .deleteRule(let id):
            guard let index = configuration.policy.rules.position(ofID: id) else { throw ServiceError.invalidConfiguration("Unknown rule") }
            configuration.policy.rules.remove(at: index)
        case .setRuleEnabled(let id, let enabled):
            guard let index = configuration.policy.rules.position(ofID: id) else { throw ServiceError.invalidConfiguration("Unknown rule") }
            // As the app writes it: a rule that is on says nothing about it.
            configuration.policy.rules[index].enabled = enabled ? nil : false
        case .upsertGroup(let group): upsert(group, in: &configuration)
        case .deleteGroup(let id, let deleteRules):
            guard (configuration.policy.groups ?? []).contains(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown group") }
            if deleteRules { configuration.policy.rules.removeRules(inGroup: id) }
            configuration.policy.groups?.removeAll { $0.id == id }
        case .replaceNameList(let group, let names): configuration = try replacing(group, names: names, in: configuration)
        case .upsertProfile(let profile):
            if let index = configuration.profiles.firstIndex(where: { $0.id == profile.id }) {
                configuration.profiles[index] = profile
            } else {
                configuration.profiles.append(profile)
            }
        case .deleteProfile(let id):
            guard configuration.profiles.contains(where: { $0.id == id }) else { throw ServiceError.invalidConfiguration("Unknown profile") }
            configuration.profiles.removeAll { $0.id == id }
            if active == id { active = nil }
        case .setOperationMode(let mode): configuration.policy.mode = mode
        case .setActiveProfile(let id): active = id
        case .replaceConfiguration(let replacement):
            configuration = replacement
            configuration.policy.filterEnabled = nil
            if let id = active, !replacement.profiles.contains(where: { $0.id == id }) { active = nil }
        }
    }
}

/// The rules of this boot that end with a login session. A file from before a restart can bring one back whose session number is taken again by
/// now, and nothing in the rule tells: so one that comes with a whole configuration counts only if it was here since the restart.
struct LoginSessionRules {
    /// No session has this name, so such a rule matches nothing until `endedRuleIDs` finds it.
    static let ended = "ended"
    /// So many deleted ones are kept over a restart of the service, for the size of its state file.
    private static let maximumDeleted = 500
    private var tokens: [String: String]

    /// - Parameter deleted: what `deleted(from:)` gave before the service restarted in this boot.
    init(deleted: [String: String] = [:]) { tokens = deleted }

    /// The rules seen that `rules` no longer has. Those it has are found there again.
    func deleted(from rules: RuleList) -> [String: String] {
        let gone = tokens.filter { rules.position(ofID: $0.key) == nil }
        guard gone.count > Self.maximumDeleted else { return gone }
        return Dictionary(uniqueKeysWithValues: gone.sorted { $0.key < $1.key }.prefix(Self.maximumDeleted).map { ($0.key, $0.value) })
    }

    private static func token(of rule: Rule) -> String? { rule.lifetime?.kind.tokenBinding == .loginSession ? rule.lifetime?.token : nil }

    private mutating func note(_ rules: [Rule]) {
        for rule in rules { if let token = Self.token(of: rule) { tokens[rule.id] = token } }
    }
    /// - Parameter rules: what `operations` made of `saved`.
    mutating func endOthers(in rules: inout RuleList, after operations: [ConfigurationOperation], on saved: RuleList) {
        note(saved.individual)
        // A client puts what it saves shortly after one another into one change.
        note(operations.compactMap { if case .upsertRule(let rule) = $0 { rule } else { nil } })
        guard operations.contains(where: { if case .replaceConfiguration = $0 { true } else { false } }) else { return }
        let others = rules.individual.filter { rule in Self.token(of: rule).map { $0 != tokens[rule.id] } ?? false }
        for rule in others { if let index = rules.position(ofID: rule.id) { rules[index].lifetime?.token = Self.ended } }
    }
}
