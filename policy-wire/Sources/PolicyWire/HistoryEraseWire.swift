import Foundation

// Erasing the recorded history (history-store-design.md, section 9, answer 2): an optional agent call (invariants.md X14), writers only.

/// `eraseHistory`: delete the connection rows, the time buckets, the destination table and the stored names of every user, and empty the
/// DNS log and the aliases kept for `explain`.
public struct EraseHistoryRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// Also forget each rule's last-used date and count. nil or false keeps them.
    public var includeRuleUsage: Bool? = nil
    public init(includeRuleUsage: Bool? = nil) { self.includeRuleUsage = includeRuleUsage }
}

public struct EraseHistoryResult: Codable, Equatable, Sendable {
    /// Connection rows removed, over all users.
    public var connections: Int
    /// Program and server pairs removed.
    public var destinations: Int
    /// Rules whose usage was removed too (0 when it was kept).
    public var ruleUsage: Int
    /// The statistics store's generation after the erase, which is committed to disk before the reply.
    public var generation: UInt64
    public init(connections: Int, destinations: Int, ruleUsage: Int, generation: UInt64) {
        self.connections = connections
        self.destinations = destinations
        self.ruleUsage = ruleUsage
        self.generation = generation
    }
}
