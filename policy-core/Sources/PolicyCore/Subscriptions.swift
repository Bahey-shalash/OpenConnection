import Foundation

public enum RuleImportStrategy: String, Codable { case retainExisting, preferImported, replaceGroup }

public enum RuleImporter {
    /// Equivalence is our canonical rule schema excluding ID, enabled state and group assignment.
    public static func merge(_ imported: [Rule], into policy: Policy, groupID: String, strategy: RuleImportStrategy) throws -> Policy {
        guard policy.groups?.contains(where: { $0.id == groupID }) == true else { throw PolicyError.invalid("Import target group does not exist") }
        var result = policy
        var incoming = imported
        for index in incoming.indices {
            incoming[index].groupID = groupID
            try VendorValueLimits.validateImported(incoming[index])
        }
        try PolicyValidator.validateNewIDs(of: incoming, besides: policy.rules)
        // Validate duplicate IDs and malformed input before merging, even when skipped as equivalent.
        _ = try PolicyValidator.validate(Policy(rules: incoming, groups: policy.groups ?? []))
        if strategy == .replaceGroup { result.rules.removeAll { $0.groupID == groupID } }
        // Index the group's rules by equivalence key once. Removed rules leave a nil slot so later positions stay valid and order is kept.
        var slots: [Rule?] = result.rules
        var slotsByKey: [Data: [Int]] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for index in slots.indices {
            guard let existing = slots[index], existing.groupID == groupID else { continue }
            slotsByKey[try equivalenceKey(existing, encoder), default: []].append(index)
        }
        for rule in incoming {
            let signature = try equivalenceKey(rule, encoder)
            if let equivalent = slotsByKey[signature], !equivalent.isEmpty {
                if strategy == .retainExisting { continue }
                for index in equivalent { slots[index] = nil }
            }
            slotsByKey[signature] = [slots.count]
            slots.append(rule)
        }
        result.rules = slots.compactMap { $0 }
        _ = try PolicyValidator.validate(result)
        return result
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
