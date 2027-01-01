import Foundation

extension RuleList {
    /// The entries of the packed blocklists that can match a connection to `name` or to `address`, found in the tables the engine asks and
    /// not by going through the lists, which have hundreds of thousands. They are rules like any other: whether one is switched on, or left out
    /// by its list, is for the engine to judge. The entries that are kept as rules are in `individual`.
    public func packedEntries(naming name: String?, at address: String?) -> [Rule] {
        var found: Set<Int> = []
        let query = name.map { ListNameQuery(RuleMatcher.normalize($0, trailingDot: PolicyEngine.Options().trailingDot)) }
        let parsed = address.flatMap { IPAddress($0) }
        for (start, entries) in packedRuns {
            if let query { entries.collect(query, from: start, into: &found) }
            if let parsed { entries.collect(parsed, from: start, into: &found) }
        }
        return found.sorted().map { self[$0] }
    }
}
