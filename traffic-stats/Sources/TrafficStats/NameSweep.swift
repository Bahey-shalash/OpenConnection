import Foundation

extension UserTrafficHistory {
    /// Whether any tier folds swept names. Without one, a full key table sends every new name to "(other)", the rule before the
    /// tiers past 3 days.
    var sweepsNames: Bool { configuration.tiers.contains { $0.foldsSweptNames } }

    /// How long a sweep that freed nothing keeps the next one away. A sweep reads the whole history, and while more recent names than the
    /// table holds are in use (a program that contacts thousands of addresses a day), every new name would pay for one.
    static let nameSweepPauseSeconds: Int64 = 3_600

    /// Runs the name sweep unless the last one freed nothing less than an hour ago. Returns whether names were freed.
    mutating func makesRoom(for kind: CounterKind) -> Bool {
        if let pause = nameSweepPause[kind], watermark < pause { return false }
        if sweepNames(kind) {
            nameSweepPause[kind] = nil
            return true
        }
        nameSweepPause[kind] = watermark + Self.nameSweepPauseSeconds
        return false
    }

    /// The name sweep (history-store-design.md, section 2 C), run when `kind`'s table is full. The candidates are the names that
    /// nothing recent refers to: no bucket of a tier that keeps its names, no row and no destination. The tenth of them with the
    /// lowest all-time byte count (then the lowest name) is folded into "(other)" in the folding tiers and the totals, and their
    /// slots are freed. When every such name is still held by the destination table, its pairs go least recently seen first (the
    /// order of its cap) until a tenth of those names is free, so a full destination table never sends new names to "(other)".
    /// Only the state decides, so a journal replay sweeps the same names. Returns false when nothing could go.
    mutating func sweepNames(_ kind: CounterKind) -> Bool {
        var referenced = Set<UInt32>()
        for i in tiers.indices where !configuration.tiers[i].foldsSweptNames { tiers[i].collectKeys(into: &referenced) }
        for c in connections.values {
            referenced.formUnion([c.processKey, c.hostKey, c.domainKey, c.ruleKey])
            for keys in c.overflowed.values { referenced.formUnion(keys.keys) }
        }
        var held = Set<UInt32>()
        destinations.collectKeys(into: &held)
        let table = interns[Int(kind.rawValue)]
        let named = (1..<UInt32(table.names.count)).filter { !table.names[Int($0)].isEmpty && !referenced.contains(Self.key(kind, $0)) }
        let candidates = named.filter { !held.contains(Self.key(kind, $0)) }
        let victims: [UInt32]
        if !candidates.isEmpty {
            victims = table.sweepVictims(candidates) { (totals[Self.key(kind, $0)] ?? Counters()).totalBytes }
        } else {
            let destinationOnly = Set(named.map { Self.key(kind, $0) })
            guard !destinationOnly.isEmpty else { return false }
            victims = destinations.release(max(1, destinationOnly.count / 10), of: destinationOnly).map { $0 & Self.slotMask }.sorted()
        }
        guard !victims.isEmpty else { return false }
        let swept = Set(victims.map { Self.key(kind, $0) })
        for i in tiers.indices where configuration.tiers[i].foldsSweptNames { tiers[i].fold(swept) }
        let other = Self.key(kind, 0)
        for key in swept { if let t = totals.removeValue(forKey: key) { totals[other, default: Counters()].add(t) } }
        for slot in victims { interns[Int(kind.rawValue)].release(slot) }
        foldedNames &+= UInt64(victims.count)
        return true
    }
}

extension TrafficHistory {
    /// Forgets which name sweeps are paused. A snapshot does not hold the pauses, so the store calls this when it writes one: the journal
    /// then replays into the same names.
    mutating func endNameSweepPauses() { for user in partitions.keys { partitions[user]?.nameSweepPause = [:] } }
}
