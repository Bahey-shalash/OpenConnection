import Foundation

public enum RuleImportStrategy: String, Codable { case retainExisting, preferImported, replaceGroup }

public enum RuleImporter {
    /// Equivalence is our canonical rule schema excluding ID, enabled state and group assignment. A rule of the group with the ID of an imported
    /// one is the same rule, edited since: IDs are made from the content of the file, so importing it again brings the same ones.
    public static func merge(_ imported: some Sequence<Rule>, into policy: Policy, groupID: String, strategy: RuleImportStrategy) throws -> Policy {
        guard policy.groups?.contains(where: { $0.id == groupID }) == true else { throw PolicyError.invalid("Import target group does not exist") }
        var result = policy
        let incoming = RuleList(imported, inGroup: groupID)
        // A packed entry has neither of the numbers that are checked here.
        for rule in incoming.individual { try VendorValueLimits.validateImported(rule) }
        try PolicyValidator.validateNewIDs(of: incoming, besides: policy.rules)
        // Validate duplicate IDs and malformed input before merging, even when skipped as equivalent.
        _ = try PolicyValidator.validate(Policy(rules: incoming, groups: policy.groups ?? []))
        if strategy == .replaceGroup { result.rules.removeRules(inGroup: groupID) }
        // A whole list whose entries all differ takes the group's place as it is: 150,000 rules are neither made nor compared.
        if result.rules.rules(inGroup: groupID).isEmpty, incoming.individual.isEmpty, incoming.packedRuns.count == 1,
            incoming.packedRuns[0].entries.hasRepeatedValues == false
        {
            result.rules.append(incoming)
            _ = try PolicyValidator.validate(result)
            return result
        }
        // Index the group's rules by equivalence key once. Removed rules leave a nil slot so later positions stay valid and order is kept.
        var slots: [Rule?] = Array(result.rules)
        var slotsByKey: [Data: [Int]] = [:]
        var slotByID: [String: Int] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for index in slots.indices {
            guard let existing = slots[index], existing.groupID == groupID else { continue }
            slotsByKey[try equivalenceKey(existing, encoder), default: []].append(index)
            slotByID[existing.id] = index
        }
        let pairs = strategy == .retainExisting ? try missingPairs(of: incoming, in: slots.compactMap { $0 }, groupID: groupID) : [:]
        slots += incoming.rules(withIDs: Set(pairs.keys)).compactMap { pairs[$0.id] ?? nil }
        for rule in incoming where pairs[rule.id] == nil {
            let signature = try equivalenceKey(rule, encoder)
            let same = (slotsByKey[signature] ?? []) + [slotByID[rule.id]].compactMap { $0 }
            if !same.isEmpty, strategy == .retainExisting { continue }
            for index in same { slots[index] = nil }
            slotsByKey[signature] = [slots.count]
            slots.append(rule)
        }
        result.rules = RuleList(slots.compactMap { $0 })
        _ = try PolicyValidator.validate(result)
        return result
    }
    /// What comes of the rules that are two for one choice, by their IDs: none comes without the other. nil inside: it stays away.
    private static func missingPairs(of incoming: RuleList, in rules: [Rule], groupID: String) throws -> [String: Rule?] {
        let seconds = incoming.secondIDs
        guard !seconds.isEmpty else { return [:] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let (ids, there) = (Set(rules.map(\.id)), rules.filter { $0.groupID == groupID })
        let known = Dictionary(try there.map { (try equivalenceKey($0, encoder), $0) }, uniquingKeysWith: { first, _ in first })
        let edited = Set(there.map(\.id))
        var pairs: [String: Rule?] = [:]
        for id in seconds {
            guard var second = incoming.rule(id), let first = incoming.rule(RulePair.first(of: id)) else { continue }
            if let old = known[try equivalenceKey(first, encoder)] {
                // The same is here by path: only what it lacks comes.
                (second.id, second.enabled) = (old.id + RulePair.suffix, old.enabled)
                let isHere = try known[equivalenceKey(second, encoder)] != nil || ids.contains(second.id)
                (pairs[first.id], pairs[id]) = (.some(nil), .some(isHere ? nil : second))
            } else {
                // One with its ID was edited since.
                let isHere = edited.contains(first.id) || edited.contains(id)
                (pairs[first.id], pairs[id]) = (.some(isHere ? nil : first), .some(isHere ? nil : second))
            }
        }
        return pairs
    }
    /// The same for two rules that differ only in their ID, their switch or their group.
    private static func equivalenceKey(_ rule: Rule, _ encoder: JSONEncoder) throws -> Data {
        var content = rule
        content.id = ""
        content.enabled = nil
        content.groupID = nil
        return try encoder.encode(content)
    }
}
