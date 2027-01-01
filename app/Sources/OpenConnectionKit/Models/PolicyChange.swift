import Foundation
import PolicyCore
import PolicyWire

/// What one action of the person changed in the rules, groups and profiles. Its inverse takes it back.
struct PolicyChange {
    /// How much of a change still fitted what was there.
    enum Outcome { case whole, part, nothing }
    /// What happens with new apps while no profile is active, and whether those from Apple need a rule.
    struct Strictness: Equatable {
        let mode: OperationMode
        let allowsApplePrograms: Bool
    }
    struct Entry<Value> {
        let id: String
        /// Where the value stood, so that it comes back to its place.
        let index: Int
        let old: Value?
        let new: Value?
        var inverse: Entry { Entry(id: id, index: index, old: new, new: old) }
    }
    private(set) var rules: [Entry<Rule>]
    private(set) var groups: [Entry<RuleGroup>]
    private(set) var profiles: [Entry<Profile>]
    private(set) var ruleMetadata: [Entry<RuleMetadata>]
    private(set) var groupMetadata: [Entry<GroupMetadata>]
    /// Temporary rules that ran out and still wait to be made permanent or dismissed.
    private(set) var expired: [Entry<Rule>]
    /// The active profile before and after, when it changed.
    private(set) var activeProfile: (old: String?, new: String?)?
    /// What happens with new apps, before and after, when the action changed it: switching to a profile does. With the service this follows
    /// from the profile.
    private(set) var mode: (old: OperationMode?, new: OperationMode?)?
    /// What a preset is made of, before and after, when the action chose one (`FirewallPreset`).
    private(set) var strictness: (old: Strictness, new: Strictness)?

    var isEmpty: Bool {
        rules.isEmpty && groups.isEmpty && profiles.isEmpty && groupMetadata.isEmpty && expired.isEmpty && activeProfile == nil && strictness == nil
    }
    var inverse: PolicyChange {
        var c = self
        c.rules = rules.map(\.inverse)
        c.groups = groups.map(\.inverse)
        c.profiles = profiles.map(\.inverse)
        c.ruleMetadata = ruleMetadata.map(\.inverse)
        c.groupMetadata = groupMetadata.map(\.inverse)
        c.expired = expired.map(\.inverse)
        c.activeProfile = activeProfile.map { ($0.new, $0.old) }
        c.mode = mode.map { ($0.new, $0.old) }
        c.strictness = strictness.map { ($0.new, $0.old) }
        return c
    }

    init(from a: RuleRepository.Mark, to b: RuleRepository.Mark) {
        let changed = b.policy.rules.changes(from: a.policy.rules)
        rules = Self.entries(
            Array(a.policy.rules[changed.start..<changed.oldEnd]), Array(b.policy.rules[changed.start..<changed.end]), from: changed.start, id: \.id)
        groups = Self.entries(a.policy.groups ?? [], b.policy.groups ?? [], id: \.id)
        profiles = Self.entries(a.profiles, b.profiles, id: \.id)
        ruleMetadata = rules.map { Entry(id: $0.id, index: 0, old: a.ruleMetadata[$0.id], new: b.ruleMetadata[$0.id]) }
        groupMetadata = Set(a.groupMetadata.keys).union(b.groupMetadata.keys).filter { a.groupMetadata[$0] != b.groupMetadata[$0] }.sorted()
            .map { Entry(id: $0, index: 0, old: a.groupMetadata[$0], new: b.groupMetadata[$0]) }
        expired = Self.entries(a.expiredTemporary, b.expiredTemporary, id: \.id)
        activeProfile = a.activeProfileID == b.activeProfileID ? nil : (a.activeProfileID, b.activeProfileID)
        // Without the service a profile brings its mode along, and the profile is then what was chosen.
        let followsProfile = activeProfile != nil || !profiles.isEmpty
        mode = !followsProfile || a.policy.mode == b.policy.mode ? nil : (a.policy.mode, b.policy.mode)
        strictness = followsProfile || a.strictness == b.strictness ? nil : (a.strictness, b.strictness)
    }

    /// The values that are not the same in both lists. What stands unchanged at both ends is skipped first, because a list can hold a hundred
    /// thousand rules and an action changes a few.
    private static func entries<Value: Equatable>(_ a: [Value], _ b: [Value], from first: Int = 0, id: (Value) -> String) -> [Entry<Value>] {
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var (endA, endB) = (a.count, b.count)
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1
            endB -= 1
        }
        let after = Dictionary(b[start..<endB].enumerated().map { (id($1), (start + $0, $1)) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var out: [Entry<Value>] = []
        for i in start..<endA {
            let key = id(a[i])
            seen.insert(key)
            let new = after[key]?.1
            if new != a[i] { out.append(Entry(id: key, index: first + i, old: a[i], new: new)) }
        }
        for i in start..<endB where !seen.contains(id(b[i])) { out.append(Entry(id: id(b[i]), index: first + i, old: nil, new: b[i])) }
        return out
    }

    /// Puts the new values into a list that may have changed since: each by its ID, everything else untouched.
    static func apply<Value>(_ entries: [Entry<Value>], to list: inout [Value], id: (Value) -> String) {
        guard !entries.isEmpty else { return }
        var open = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        list = list.compactMap { value in
            guard let e = open.removeValue(forKey: id(value)) else { return value }
            return e.new
        }
        for e in entries where open[e.id] != nil { if let new = e.new { list.insert(new, at: min(e.index, list.count)) } }
    }

    /// The same for the rules, without going through a long list for every one of its entries.
    static func apply(_ entries: [Entry<Rule>], to list: inout RuleList) {
        guard !entries.isEmpty else { return }
        var open = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for old in list.rules(withIDs: Set(open.keys)) {
            if let new = open.removeValue(forKey: old.id)?.new, let position = list.position(ofID: old.id) { list[position] = new }
        }
        list.removeRules(withIDs: Set(entries.filter { $0.new == nil && open[$0.id] == nil }.map(\.id)))
        for e in entries where open[e.id] != nil { if let new = e.new { list.insert(new, at: min(e.index, list.count)) } }
    }

    /// The part of the change that still starts from what is there now. Whatever was changed again since (by the service, a list update,
    /// another program) is left alone, so that an old value never replaces a newer one.
    func fitting(_ now: RuleRepository.Mark, switchesProfile: Bool) -> PolicyChange {
        func fits<Value: Codable & Equatable>(_ e: Entry<Value>, _ current: Value?) -> Bool { Self.same(e.old, current) }
        func current<Value>(_ list: [Value], _ ids: [String], id: (Value) -> String) -> [String: Value] {
            guard !ids.isEmpty else { return [:] }
            let wanted = Set(ids)
            return Dictionary(list.compactMap { wanted.contains(id($0)) ? (id($0), $0) : nil }, uniquingKeysWith: { first, _ in first })
        }
        var c = self
        let (nowRules, nowGroups) = (
            Dictionary(now.policy.rules.rules(withIDs: Set(rules.map(\.id))).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            current(now.policy.groups ?? [], groups.map(\.id), id: \.id)
        )
        let (nowProfiles, nowExpired) = (
            current(now.profiles, profiles.map(\.id), id: \.id), current(now.expiredTemporary, expired.map(\.id), id: \.id)
        )
        c.rules = rules.filter { Self.same(Self.plain($0.old), Self.plain(nowRules[$0.id])) }
        c.groups = groups.filter { fits($0, nowGroups[$0.id]) }
        c.profiles = profiles.filter { fits($0, nowProfiles[$0.id]) }
        c.expired = expired.filter { fits($0, nowExpired[$0.id]) }
        let kept = Set(c.rules.map(\.id))
        c.ruleMetadata = ruleMetadata.filter { kept.contains($0.id) }
        // A group that stays as it is keeps its name too.
        let left = Set(groups.map(\.id)).subtracting(c.groups.map(\.id))
        c.groupMetadata = groupMetadata.filter { !left.contains($0.id) && fits($0, now.groupMetadata[$0.id]) }
        if !switchesProfile || activeProfile.map({ $0.old != now.activeProfileID }) == true { c.activeProfile = nil }
        if let mode, mode.old != now.policy.mode { c.mode = nil }
        if let strictness, strictness.old != now.strictness { c.strictness = nil }
        return c
    }
    var size: Int {
        rules.count + groups.count + profiles.count + groupMetadata.count + expired.count + (activeProfile == nil ? 0 : 1) + (strictness == nil ? 0 : 1)
    }

    /// A rule that is on may say so or say nothing, as in a policy file written by hand. Both are the same rule.
    private static func plain(_ rule: Rule?) -> Rule? {
        guard var rule, rule.enabled == true else { return rule }
        rule.enabled = nil
        return rule
    }

    /// Whether two values are the same after a round trip to the service, which keeps dates in whole seconds.
    private static func same<Value: Codable & Equatable>(_ a: Value?, _ b: Value?) -> Bool {
        if a == b { return true }
        guard let a, let b else { return false }
        func sent(_ value: Value) -> Value? { (try? WireCoding.encoder.encode(value)).flatMap { try? WireCoding.decoder.decode(Value.self, from: $0) } }
        return sent(a) == sent(b)
    }
}

extension RuleRepository {
    /// Everything an action of the person can change. Copies share their storage until something changes.
    struct Mark {
        let policy: Policy
        let profiles: [Profile]
        let ruleMetadata: [String: RuleMetadata]
        let groupMetadata: [String: GroupMetadata]
        let expiredTemporary: [Rule]
        let activeProfileID: String?
        let strictness: PolicyChange.Strictness
    }
    var mark: Mark {
        Mark(
            policy: policy, profiles: profiles, ruleMetadata: ruleMetadata, groupMetadata: groupMetadata, expiredTemporary: expiredTemporary,
            activeProfileID: activeProfileID,
            strictness: PolicyChange.Strictness(mode: policy.mode ?? .interactive, allowsApplePrograms: settings.general.allowApplePrograms))
    }

    /// Makes a change that was worked out before: the way back of an action, or the way forward again. What something else changed there since
    /// stays as it is.
    func apply(_ whole: PolicyChange) throws -> PolicyChange.Outcome {
        try guardEditing()
        // The person may have turned the switching of profiles off since.
        let change = whole.fitting(mark, switchesProfile: settings.security.allowProfileSwitching)
        guard !change.isEmpty else { return .nothing }
        var candidate = policy
        PolicyChange.apply(change.rules, to: &candidate.rules)
        var newGroups = candidate.groups ?? []
        PolicyChange.apply(change.groups, to: &newGroups, id: \.id)
        candidate.groups = newGroups.isEmpty ? nil : newGroups
        var newProfiles = profiles
        PolicyChange.apply(change.profiles, to: &newProfiles, id: \.id)
        // What is left no longer fits together, say because a rule was put into a group that would go. It never will again, so the step gives way
        // instead of standing before the older ones.
        do { try commit(candidate, profiles: newProfiles) } catch { return .nothing }
        for e in change.ruleMetadata {
            var next = e.new
            // How often a rule was used in the meantime is not part of what the person did.
            if let used = ruleMetadata[e.id] {
                next?.lastUsedAt = used.lastUsedAt
                next?.useCount = used.useCount
            }
            ruleMetadata[e.id] = next
        }
        for e in change.groupMetadata { groupMetadata[e.id] = e.new }
        // Its name is free again, whatever was noted about it since.
        for e in change.groups where e.new == nil { groupMetadata[e.id] = nil }
        PolicyChange.apply(change.expired, to: &expiredTemporary, id: \.id)
        // What others refer to comes first and goes last.
        emit(
            change.profiles.compactMap { $0.new.map { .upsertProfile($0) } } + change.groups.compactMap { $0.new.map { .upsertGroup($0) } }
                + change.rules.compactMap { $0.new.map { .upsertRule($0) } } + change.rules.filter { $0.new == nil }.map { .deleteRule(id: $0.id) }
                + change.groups.filter { $0.new == nil }.map { .deleteGroup(id: $0.id, deleteRules: false) }
                + change.profiles.filter { $0.new == nil }.map { .deleteProfile(id: $0.id) })
        if let active = change.activeProfile { activeProfileID = active.new }
        // One that was made and turned on in two steps goes with the first of them.
        if let id = activeProfileID, !profiles.contains(where: { $0.id == id }) { activeProfileID = nil }
        // Without the service the app applies the mode itself.
        if !isRemote, let mode = change.mode, let new = mode.new { self.mode = new }
        if let new = change.strictness?.new {
            settings.general.allowApplePrograms = new.allowsApplePrograms
            mode = new.mode
        }
        persist()
        return change.size == whole.size ? .whole : .part
    }
}
