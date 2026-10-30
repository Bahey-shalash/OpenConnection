import Foundation

extension UserTrafficHistory {
    /// Whether any tier folds swept names. Without one, a full key table sends every new name to "(other)", the rule before the
    /// tiers past 3 days.
    var sweepsNames: Bool { configuration.tiers.contains { $0.foldsSweptNames } }

    /// The name sweep (history-store-design.md, section 2 C), run when `kind`'s table is full. The candidates are the names that
    /// nothing recent refers to: no bucket of a tier that keeps its names, no row and no destination. The tenth of them with the
    /// lowest all-time byte count (then the lowest name) is folded into "(other)" in the folding tiers and the totals, and their
    /// slots are freed. Only the state decides, so a journal replay sweeps the same names. Returns false when nothing could go.
    mutating func sweepNames(_ kind: CounterKind) -> Bool {
        var referenced = Set<UInt32>()
        for i in tiers.indices where !configuration.tiers[i].foldsSweptNames { tiers[i].collectKeys(into: &referenced) }
        for c in connections.values {
            referenced.formUnion([c.processKey, c.hostKey, c.domainKey, c.ruleKey])
            for keys in c.overflowed.values { referenced.formUnion(keys.keys) }
        }
        destinations.collectKeys(into: &referenced)
        let table = interns[Int(kind.rawValue)]
        let candidates = (1..<UInt32(table.names.count)).filter { !table.names[Int($0)].isEmpty && !referenced.contains(Self.key(kind, $0)) }
        guard !candidates.isEmpty else { return false }
        let victims = table.sweepVictims(candidates) { (totals[Self.key(kind, $0)] ?? Counters()).totalBytes }
        let swept = Set(victims.map { Self.key(kind, $0) })
        for i in tiers.indices where configuration.tiers[i].foldsSweptNames { tiers[i].fold(swept) }
        let other = Self.key(kind, 0)
        for key in swept { if let t = totals.removeValue(forKey: key) { totals[other, default: Counters()].add(t) } }
        for slot in victims { interns[Int(kind.rawValue)].release(slot) }
        foldedNames &+= UInt64(victims.count)
        return true
    }
}
