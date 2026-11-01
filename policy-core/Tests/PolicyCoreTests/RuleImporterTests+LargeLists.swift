import Foundation
import Testing
@testable import PolicyCore

/// BUG-CORE-01: `RuleImporter.merge` used to re-encode every rule of the group for every incoming rule (quadratic).
extension RuleImporterTests {
    private func domainRule(_ id: String, _ domain: String, group: String = "list", enabled: Bool? = nil) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(.domain, domain))
        rule.groupID = group
        rule.enabled = enabled
        return rule
    }
    private func policy(_ rules: [Rule]) -> Policy { Policy(rules: rules, groups: [RuleGroup(id: "list"), RuleGroup(id: "other")]) }

    @Test("a merge keeps order, winner and disabled state for every strategy")
    func mergeKeepsOrderWinnerAndDisabledStateForEveryStrategy() throws {
        let other = domainRule("other-a", "a.example", group: "other")
        let existing = [domainRule("old-a", "a.example", enabled: false), domainRule("old-b", "b.example"), other, domainRule("old-c", "c.example")]
        // Incoming: a duplicate of a, a new d, a second copy of d (equivalent to the first), and b again.
        let incoming = [domainRule("new-a", "a.example"), domainRule("new-d", "d.example"), domainRule("new-d2", "d.example"), domainRule("new-b", "b.example")]
        let base = policy(existing)

        let retained = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .retainExisting)
        #expect(retained.rules.map(\.id) == ["old-a", "old-b", "other-a", "old-c", "new-d"])
        #expect(retained.rules.first?.enabled == false, "a user-disabled rule stays disabled")

        let preferred = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .preferImported)
        #expect(preferred.rules.map(\.id) == ["other-a", "old-c", "new-a", "new-d2", "new-b"])
        #expect(preferred.rules.first { $0.id == "new-a" }?.enabled == nil)

        let replaced = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .replaceGroup)
        #expect(replaced.rules.map(\.id) == ["other-a", "new-a", "new-d2", "new-b"])
    }

    /// The three strategies by raw value, because `RuleImportStrategy` is not `Sendable`.
    private static let strategyNames = ["retainExisting", "preferImported", "replaceGroup"]

    @Test("merging twenty thousand domains into twenty thousand finishes quickly", arguments: RuleImporterTests.strategyNames)
    func mergingTwentyThousandDomainsIntoTwentyThousandFinishesQuickly(name: String) throws {
        let strategy = try #require(RuleImportStrategy(rawValue: name))
        let existing = (0..<20_000).map { domainRule("old-\($0)", "host\($0).example") }
        // Half overlap the existing rules, half are new.
        let incoming = (10_000..<30_000).map { domainRule("new-\($0)", "host\($0).example") }
        let base = policy(existing)
        let start = Date()
        let merged = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: strategy)
        #expect(Date().timeIntervalSince(start) < 30, "the merge time in seconds")
        switch strategy {
        case .retainExisting:
            #expect(merged.rules.count == 30_000)
            #expect(merged.rules[15_000].id == "old-15000")
            #expect(merged.rules.last?.id == "new-29999")
        case .preferImported:
            #expect(merged.rules.count == 30_000)
            #expect(merged.rules.first?.id == "old-0")
            #expect(merged.rules[10_000].id == "new-10000")
        case .replaceGroup:
            #expect(merged.rules.map(\.id) == incoming.map(\.id))
        }
    }

    /// Pins invariants.md K02 and M16 (BUG-CORE-01, fixed in wave 0): a 100,000-rule list merges into a 100,000-rule group with each
    /// strategy in linear time, keeping the strategy semantics.
    @Test("merging one hundred thousand rules with each strategy stays linear", arguments: RuleImporterTests.strategyNames)
    func mergingOneHundredThousandRulesWithEachStrategyStaysLinear(name: String) throws {
        let strategy = try #require(RuleImportStrategy(rawValue: name))
        let existing = (0..<100_000).map { domainRule("old-\($0)", "host\($0).example") }
        let incoming = (50_000..<150_000).map { domainRule("new-\($0)", "host\($0).example") }
        let base = policy(existing)
        let start = Date()
        let merged = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: strategy)
        #expect(Date().timeIntervalSince(start) < 60, "the merge time in seconds")
        switch strategy {
        case .retainExisting:
            #expect(merged.rules.count == 150_000)
            #expect(merged.rules[75_000].id == "old-75000")
            #expect(merged.rules.last?.id == "new-149999")
        case .preferImported:
            #expect(merged.rules.count == 150_000)
            #expect(merged.rules[49_999].id == "old-49999")
            #expect(merged.rules[50_000].id == "new-50000")
        case .replaceGroup:
            #expect(merged.rules.count == 100_000)
            #expect(merged.rules.first?.id == "new-50000")
        }
    }
}
