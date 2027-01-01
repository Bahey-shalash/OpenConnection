import Foundation
import PolicyCore
import PolicyWire

extension RuleRepository {
    // MARK: groups and blocklists
    @discardableResult public func addGroup(
        name: String, details: String = "", kind: GroupKind = .local, isBlocklist: Bool = false, subscriptionURL: String? = nil,
        enabled: Bool = true
    ) throws -> RuleGroup {
        try guardEditing()
        // The person's own list of sites is known by its name and its kind, so it can stand beside a list from elsewhere that is called the same.
        let isOwnList = name == Self.myBlocklistName && kind == .local && isBlocklist
        let trimmed = try freeGroupName(name, besides: isOwnList ? [.imported, .subscribed, .builtIn] : [])
        let group = RuleGroup(id: UUID().uuidString, enabled: enabled, isBlocklist: isBlocklist)
        var candidate = policy
        candidate.groups = (candidate.groups ?? []) + [group]
        try commit(candidate)
        groupMetadata[group.id] = GroupMetadata(name: trimmed, details: details, kind: kind, subscriptionURL: subscriptionURL)
        emit([.upsertGroup(group)])
        persist()
        return group
    }
    /// The name without the space around it, when no group has it.
    private func freeGroupName(_ name: String, besides kinds: Set<GroupKind> = []) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid(tr("Enter a name for the group.")) }
        guard !groupMetadata.values.contains(where: { !kinds.contains($0.kind) && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw StoreError.invalid(tr("A group named %@ already exists.", trimmed))
        }
        return trimmed
    }
    public func setGroupEnabled(_ enabled: Bool, groupID: String) throws {
        try guardEditing()
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { throw StoreError.notFound }
        var candidate = policy
        candidate.groups?[i].enabled = enabled
        try commit(candidate)
        emit([.upsertGroup(candidate.groups![i])])
    }
    public func renameGroup(_ id: String, name: String, details: String) throws {
        try guardEditing()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid(tr("Enter a name for the group.")) }
        // A list that came without a name has nothing written down about it yet.
        guard groups.contains(where: { $0.id == id }) else { throw StoreError.notFound }
        var meta = groupMetadata[id] ?? GroupMetadata(name: trimmed)
        if groupMetadata.contains(where: { $0.key != id && $0.value.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            throw StoreError.invalid(tr("A group named %@ already exists.", trimmed))
        }
        meta.name = trimmed
        meta.details = details
        groupMetadata[id] = meta
        persist()
    }
    public func updateGroupMetadata(_ id: String, _ change: (inout GroupMetadata) -> Void) {
        guard var meta = groupMetadata[id] else { return }
        change(&meta)
        groupMetadata[id] = meta
        persist()
    }
    public func deleteGroup(_ id: String, deleteRules: Bool) throws {
        try guardEditing()
        var candidate = policy
        candidate.groups?.removeAll { $0.id == id }
        let members = candidate.rules.rules(inGroup: id).map(\.id)
        var kept: [Rule] = []
        if deleteRules {
            candidate.rules.removeRules(inGroup: id)
        } else {
            candidate.rules = RuleList(
                candidate.rules.map { rule in
                    guard rule.groupID == id else { return rule }
                    var rule = rule
                    (rule.groupID, rule.enabled) = (nil, false)
                    kept.append(rule)
                    return rule
                })
        }
        let wasOn = groups.contains { $0.id == id && $0.enabled && $0.disabledInProfiles?.isEmpty != false }
        try commit(candidate)
        // What ran out in a group that was on everywhere held without it as well, and may again.
        if wasOn { for i in expiredTemporary.indices where expiredTemporary[i].groupID == id { expiredTemporary[i].groupID = nil } }
        groupMetadata.removeValue(forKey: id)
        if deleteRules { for m in members { ruleMetadata.removeValue(forKey: m) } } else { approveNot(members) }
        // Kept rules are rewritten first, because the service refuses to delete a group that rules still reference.
        emit(kept.map { .upsertRule($0) } + [.deleteGroup(id: id, deleteRules: deleteRules)])
        persist()
    }

    /// Imports a blocklist's domains into a (new or existing) blocklist group. Parsing is `BlocklistParser`; no network.
    @discardableResult public func importBlocklist(_ data: Data, name: String, into existing: String? = nil, subscriptionURL: String? = nil) throws -> (
        group: RuleGroup, imported: Int, rejectedLines: [Int]
    ) {
        try guardEditing()
        let parsed = try BlocklistParser.parse(data, isPublicSuffix: RegistrableDomain.isPublicSuffix)
        // An error page or an emptied file would otherwise switch off everything the list blocks.
        guard !parsed.domains.isEmpty else { throw StoreError.invalid(tr("This file has no name to block, so nothing was changed.")) }
        if let existing, link?.isPartial(blocklist: existing) == true {
            throw StoreError.invalid(tr("The service sent only part of this blocklist, so it cannot be refreshed from here."))
        }
        let known = groups.first { $0.id == existing && $0.isBlocklist }
        // The list was removed while its new entries were on the way.
        if existing != nil && known == nil { throw StoreError.notFound }
        let kind = subscriptionURL == nil ? GroupKind.imported : .subscribed
        let group = known ?? RuleGroup(id: UUID().uuidString, enabled: true, isBlocklist: true)
        let title = try known == nil ? freeGroupName(name) : name
        // The list as the publisher has it now, so that a refresh removes entries they dropped. One that was switched off stays off.
        var incoming = BlocklistParser.rules(from: parsed, groupID: group.id)
        incoming.switchOff(policy.rules.rules(inGroup: group.id).switchedOffIDs)
        try setEntries(incoming, of: group)
        if known == nil { groupMetadata[group.id] = GroupMetadata(name: title, kind: kind, subscriptionURL: subscriptionURL) }
        updateGroupMetadata(group.id) {
            $0.lastChecked = now
            $0.lastChanged = now
            $0.lastError = nil
        }
        return (group, incoming.count, parsed.rejectedLineNumbers)
    }
    /// What importing a file of rules did: how many it brought, and what is to be said about whose they are.
    public struct ImportedRules: Equatable, Sendable {
        public var count = 0
        public var notes: [String] = []
    }
    /// Merges a rule file (our JSON policy format) into a group with a chosen strategy.
    @discardableResult public func importRules(
        _ rules: [Rule], intoGroup id: String, strategy: RuleImportStrategy, hasAccount: (UInt32) -> Bool = { getpwuid($0) != nil }
    ) throws -> ImportedRules {
        try guardEditing()
        // Such a file does not say who made it, so only a number that has no account here can be this person's earlier one.
        let owned = rules.compactMap(\.userID).map { ($0, 1) }
        let owners = FileOwners(ruleCounts: Dictionary(owned, uniquingKeysWith: +), me: getuid()) { !hasAccount($0) }
        let before = Set(policy.rules.map(\.id))
        // An imported rule may have the ID of the one it replaces, so what the group had is compared by content.
        let had = Dictionary(self.rules(inGroup: id).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A rule of a profile that is not here would spoil every later change. As when a profile is deleted it is kept switched off:
        // for every profile it would hold for more than it was made for.
        let known = Set(profiles.map(\.id))
        var copies = copies(inGroup: id, besides: Set(rules.map(\.id)))
        var incoming: [Rule] = []
        var strays: [Rule] = []
        func livesElsewhere(_ rule: String) -> Bool { policy.rules.rule(rule).map { $0.groupID != id } ?? false }
        let seconds = rules.contains { $0.id.hasSuffix(RulePair.suffix) } ? RuleList(rules).secondIDs : []
        // The new ID of the first of two: the second follows it, wherever it stands in the file.
        var renamed: [String: String] = [:]
        for var rule in rules {
            if let moved = owners.moved, rule.userID == moved { rule.userID = getuid() }
            let isStray = rule.profileID.map(known.contains) == false
            if isStray { (rule.profileID, rule.enabled) = (nil, false) }
            let isSecond = seconds.contains(rule.id)
            let isPaired = isSecond || !seconds.isEmpty && seconds.contains(rule.id + RulePair.suffix)
            // The rule this one is a copy of lives elsewhere: it was exported from another group, or taken out of this one. It stays as it is.
            if livesElsewhere(rule.id) || isPaired && livesElsewhere(RulePair.partner(of: rule.id)) {
                let copy = copies[rule.destination?.value ?? ""]?.firstIndex { Self.content(of: $0) == Self.content(of: rule) }
                let found = copy.flatMap { copies[rule.destination?.value ?? ""]?.remove(at: $0).id }
                if isPaired {
                    let first = RulePair.first(of: rule.id)
                    let new = renamed[first] ?? found.map(RulePair.first) ?? UUID().uuidString
                    renamed[first] = new
                    rule.id = isSecond ? new + RulePair.suffix : new
                } else {
                    rule.id = found ?? UUID().uuidString
                }
            }
            if isStray { strays.append(rule) } else { incoming.append(rule) }
        }
        do {
            var merged = try RuleImporter.merge(incoming, into: policy, groupID: id, strategy: strategy)
            // Without its profile a stray can look like a rule for every profile. It is added after the others and never takes such a rule's place.
            if !strays.isEmpty { merged = try RuleImporter.merge(strays, into: merged, groupID: id, strategy: .retainExisting) }
            policy = merged
        } catch { throw StoreError.invalid(errorText(error)) }
        let unplaced = Set(strays.map(\.id))
        let changed = self.rules(inGroup: id).filter { had[$0.id] != $0 }
        for r in changed {
            var meta = before.contains(r.id) ? metadata(for: r.id) : RuleMetadata(createdAt: now, approved: !markNewRulesUnapproved)
            meta.modifiedAt = now
            if unplaced.contains(r.id) { meta.approved = false }
            ruleMetadata[r.id] = meta
        }
        let after = Set(policy.rules.map(\.id))
        emit(before.subtracting(after).sorted().map { .deleteRule(id: $0) } + changed.map { .upsertRule($0) })
        persist()
        // Rules that were there already did not come from the file, unless it took the place of all of them.
        let halves = policy.rules.secondIDs
        let count = Set(changed.map { halves.contains($0.id) ? RulePair.first(of: $0.id) : $0.id }).count
        return ImportedRules(count: strategy == .replaceGroup ? self.rules(inGroup: id).shownCount : count, notes: owners.notes)
    }
    /// The rules an earlier import may have made as copies of rules that live elsewhere, by where they lead. One that the file names itself
    /// stands for itself.
    private func copies(inGroup id: String, besides named: Set<String>) -> [String: [Rule]] {
        Dictionary(grouping: rules(inGroup: id).individual.filter { !named.contains($0.id) }) { $0.destination?.value ?? "" }
    }
    /// The same for two rules that say the same, whatever their identifier, their switch and their group.
    private static func content(of rule: Rule) -> Rule {
        var content = rule
        (content.id, content.enabled, content.groupID) = ("", nil, nil)
        return content
    }
    public func exportRules(inGroup id: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(rules(inGroup: id))
    }
}
