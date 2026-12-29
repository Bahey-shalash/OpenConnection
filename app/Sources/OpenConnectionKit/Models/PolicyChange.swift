import Foundation
import PolicyCore
import PolicyWire

/// What one action of the person changed in the rules, groups and profiles. Its inverse takes it back.
struct PolicyChange {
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
    /// The active profile before and after, when it changed.
    private(set) var activeProfile: (old: String?, new: String?)?

    var isEmpty: Bool { rules.isEmpty && groups.isEmpty && profiles.isEmpty && groupMetadata.isEmpty && activeProfile == nil }
    var inverse: PolicyChange {
        var c = self
        c.rules = rules.map(\.inverse)
        c.groups = groups.map(\.inverse)
        c.profiles = profiles.map(\.inverse)
        c.ruleMetadata = ruleMetadata.map(\.inverse)
        c.groupMetadata = groupMetadata.map(\.inverse)
        c.activeProfile = activeProfile.map { ($0.new, $0.old) }
        return c
    }

    init(from a: RuleRepository.Mark, to b: RuleRepository.Mark) {
        rules = Self.entries(a.policy.rules, b.policy.rules, id: \.id)
        groups = Self.entries(a.policy.groups ?? [], b.policy.groups ?? [], id: \.id)
        profiles = Self.entries(a.profiles, b.profiles, id: \.id)
        ruleMetadata = rules.map { Entry(id: $0.id, index: 0, old: a.ruleMetadata[$0.id], new: b.ruleMetadata[$0.id]) }
        groupMetadata = Set(a.groupMetadata.keys).union(b.groupMetadata.keys).filter { a.groupMetadata[$0] != b.groupMetadata[$0] }.sorted()
            .map { Entry(id: $0, index: 0, old: a.groupMetadata[$0], new: b.groupMetadata[$0]) }
        activeProfile = a.activeProfileID == b.activeProfileID ? nil : (a.activeProfileID, b.activeProfileID)
    }

    /// The values that are not the same in both lists. What stands unchanged at both ends is skipped first, because a list can hold a hundred
    /// thousand rules and an action changes a few.
    private static func entries<Value: Equatable>(_ a: [Value], _ b: [Value], id: (Value) -> String) -> [Entry<Value>] {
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
            if new != a[i] { out.append(Entry(id: key, index: i, old: a[i], new: new)) }
        }
        for i in start..<endB where !seen.contains(id(b[i])) { out.append(Entry(id: id(b[i]), index: i, old: nil, new: b[i])) }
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
}

extension RuleRepository {
    /// Everything an action of the person can change. Copies share their storage until something changes.
    struct Mark {
        let policy: Policy
        let profiles: [Profile]
        let ruleMetadata: [String: RuleMetadata]
        let groupMetadata: [String: GroupMetadata]
        let activeProfileID: String?
    }
    var mark: Mark {
        Mark(policy: policy, profiles: profiles, ruleMetadata: ruleMetadata, groupMetadata: groupMetadata, activeProfileID: activeProfileID)
    }

    /// Makes a change that was worked out before: the way back of an action, or the way forward again.
    func apply(_ change: PolicyChange) throws {
        try guardEditing()
        var candidate = policy
        PolicyChange.apply(change.rules, to: &candidate.rules, id: \.id)
        var newGroups = candidate.groups ?? []
        PolicyChange.apply(change.groups, to: &newGroups, id: \.id)
        candidate.groups = newGroups.isEmpty ? nil : newGroups
        var newProfiles = profiles
        PolicyChange.apply(change.profiles, to: &newProfiles, id: \.id)
        try commit(candidate, profiles: newProfiles)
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
        // What others refer to comes first and goes last.
        emit(
            change.profiles.compactMap { $0.new.map { .upsertProfile($0) } } + change.groups.compactMap { $0.new.map { .upsertGroup($0) } }
                + change.rules.compactMap { $0.new.map { .upsertRule($0) } } + change.rules.filter { $0.new == nil }.map { .deleteRule(id: $0.id) }
                + change.groups.filter { $0.new == nil }.map { .deleteGroup(id: $0.id, deleteRules: false) }
                + change.profiles.filter { $0.new == nil }.map { .deleteProfile(id: $0.id) })
        if let active = change.activeProfile { activeProfileID = active.new }
        persist()
    }
}
