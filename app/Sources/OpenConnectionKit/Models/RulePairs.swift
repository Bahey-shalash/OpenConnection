import Foundation
import PolicyCore
import PolicyWire

extension RuleList {
    /// The use of both rules of a pair as that of the first, which lists show: else a block that works would be among the rules never used.
    func addedUp(_ usage: [RuleUsageEntry]) -> [RuleUsageEntry] {
        let seconds = usage.filter { isSecond($0.ruleID) }
        guard !seconds.isEmpty else { return usage }
        var all = Dictionary(usage.map { ($0.ruleID, $0) }, uniquingKeysWith: { $1 })
        for second in seconds {
            all[second.ruleID] = nil
            let first = RulePair.first(of: second.ruleID)
            let own = all[first] ?? RuleUsageEntry(ruleID: first, lastMatch: 0, matchCount: 0)
            let (count, isTooMany) = own.matchCount.addingReportingOverflow(second.matchCount)
            all[first] = RuleUsageEntry(ruleID: first, lastMatch: Swift.max(own.lastMatch, second.lastMatch), matchCount: isTooMany ? .max : count)
        }
        return Array(all.values)
    }
}
