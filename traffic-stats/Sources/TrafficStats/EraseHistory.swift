import Foundation

/// What `eraseHistory` removed, summed over users.
public struct ErasedHistory: Sendable, Equatable {
    public var connections: Int
    public var destinations: Int
    /// Rules whose usage was erased too; 0 when it was kept.
    public var ruleUsage: Int
    public init(connections: Int = 0, destinations: Int = 0, ruleUsage: Int = 0) {
        self.connections = connections
        self.destinations = destinations
        self.ruleUsage = ruleUsage
    }
}

extension UserTrafficHistory {
    /// Drops the rows, every time bucket, the totals, the destination table, the stored names and the hidden digests. The clock and
    /// the salt stay. Rule usage stays unless `includingRuleUsage`.
    mutating func erase(includingRuleUsage: Bool) -> ErasedHistory {
        let erased = ErasedHistory(
            connections: connections.count, destinations: destinations.entries.count, ruleUsage: includingRuleUsage ? ruleStats.count : 0)
        interns = Self.emptyKeyTables()
        tiers = Array(repeating: TierBuckets(), count: tiers.count)
        totals = [:]
        connections = [:]
        hiddenDigests = [:]
        destinations = DestinationTable()
        shared = SharedValues()
        foldedNames = 0
        nameSweepPause = [:]
        nextSweep = 0
        if includingRuleUsage { ruleStats = [:] }
        return erased
    }
}

extension TrafficHistory {
    /// Erases every user's history (`UserTrafficHistory.erase`). A user left with nothing, not even rule usage, has no partition
    /// any more. The store's clock stays, so later events are placed as before.
    @discardableResult
    public mutating func eraseHistory(includingRuleUsage: Bool) -> ErasedHistory {
        var erased = ErasedHistory()
        for user in partitions.keys {
            let part = partitions[user]!.erase(includingRuleUsage: includingRuleUsage)
            erased.connections += part.connections
            erased.destinations += part.destinations
            erased.ruleUsage += part.ruleUsage
            if partitions[user]!.isEmpty { partitions.removeValue(forKey: user) }
        }
        return erased
    }
}
