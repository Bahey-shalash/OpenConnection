import PolicyCore

extension RuleList {
    /// The rules of a blocklist without the addresses and ranges over `BlocklistAddressLimit`, and how many of those there were. A packed
    /// list stays packed: its rules are looked at one at a time and not all made.
    func withoutTooWideAddresses() throws -> (rules: RuleList, refused: Int) {
        var refused = 0
        var kept: RuleList = try filter { rule in
            let listed = Self.addresses(of: rule)
            let wide = try listed.count { try BlocklistAddressLimit.isExceeded(by: $0) }
            refused += wide
            return wide == 0 || wide < listed.count
        }
        // What is left to do is to narrow a rule of several values, which is never packed.
        if refused > 0 {
            kept = try kept.mapIndividual { rule in
                let listed = Self.addresses(of: rule)
                let narrow = try listed.filter { try !BlocklistAddressLimit.isExceeded(by: $0) }
                if narrow.count == listed.count { return rule }
                var rule = rule
                rule.destination?.values = narrow
                return rule
            }
        }
        return (kept, refused)
    }

    private static func addresses(of rule: Rule) -> [String] {
        guard let destination = rule.destination, destination.kind == .ip || destination.kind == .cidr else { return [] }
        return destination.allValues
    }
}
