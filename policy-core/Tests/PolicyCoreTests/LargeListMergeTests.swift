import Foundation
import XCTest
@testable import PolicyCore

/// BUG-CORE-01: `RuleImporter.merge` used to re-encode every rule of the group for every incoming rule (quadratic).
final class LargeListMergeTests: XCTestCase {
    private func domainRule(_ id: String, _ domain: String, group: String = "list", enabled: Bool? = nil) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(.domain, domain))
        rule.groupID = group
        rule.enabled = enabled
        return rule
    }
    private func policy(_ rules: [Rule]) -> Policy { Policy(rules: rules, groups: [RuleGroup(id: "list"), RuleGroup(id: "other")]) }

    func testMergeKeepsOrderWinnerAndDisabledStateForAllStrategies() throws {
        let other = domainRule("other-a", "a.example", group: "other")
        let existing = [domainRule("old-a", "a.example", enabled: false), domainRule("old-b", "b.example"), other, domainRule("old-c", "c.example")]
        // Incoming: a duplicate of a, a new d, a second copy of d (equivalent to the first), and b again.
        let incoming = [domainRule("new-a", "a.example"), domainRule("new-d", "d.example"), domainRule("new-d2", "d.example"), domainRule("new-b", "b.example")]
        let base = policy(existing)

        let retained = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .retainExisting)
        XCTAssertEqual(retained.rules.map(\.id), ["old-a", "old-b", "other-a", "old-c", "new-d"])
        XCTAssertEqual(retained.rules.first?.enabled, false, "a user-disabled rule stays disabled")

        let preferred = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .preferImported)
        XCTAssertEqual(preferred.rules.map(\.id), ["other-a", "old-c", "new-a", "new-d2", "new-b"])
        XCTAssertNil(preferred.rules.first { $0.id == "new-a" }?.enabled)

        let replaced = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: .replaceGroup)
        XCTAssertEqual(replaced.rules.map(\.id), ["other-a", "new-a", "new-d2", "new-b"])
    }

    func testMergingTwentyThousandDomainsIntoTwentyThousandFinishesQuickly() throws {
        let existing = (0..<20_000).map { domainRule("old-\($0)", "host\($0).example") }
        // Half overlap the existing rules, half are new.
        let incoming = (10_000..<30_000).map { domainRule("new-\($0)", "host\($0).example") }
        let base = policy(existing)
        for strategy in [RuleImportStrategy.retainExisting, .preferImported, .replaceGroup] {
            let start = Date()
            let merged = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: strategy)
            XCTAssertLessThan(Date().timeIntervalSince(start), 30, "\(strategy)")
            switch strategy {
            case .retainExisting:
                XCTAssertEqual(merged.rules.count, 30_000)
                XCTAssertEqual(merged.rules[15_000].id, "old-15000")
                XCTAssertEqual(merged.rules.last?.id, "new-29999")
            case .preferImported:
                XCTAssertEqual(merged.rules.count, 30_000)
                XCTAssertEqual(merged.rules.first?.id, "old-0")
                XCTAssertEqual(merged.rules[10_000].id, "new-10000")
            case .replaceGroup:
                XCTAssertEqual(merged.rules.map(\.id), incoming.map(\.id))
            }
        }
    }

    /// Pins invariants.md K02 and M16 (BUG-CORE-01, fixed in wave 0): a 100,000-rule list merges into a 100,000-rule group with each
    /// strategy in linear time, keeping the strategy semantics.
    func testMergingOneHundredThousandRulesWithEachStrategyStaysLinear() throws {
        let existing = (0..<100_000).map { domainRule("old-\($0)", "host\($0).example") }
        let incoming = (50_000..<150_000).map { domainRule("new-\($0)", "host\($0).example") }
        let base = policy(existing)
        for strategy in [RuleImportStrategy.retainExisting, .preferImported, .replaceGroup] {
            let start = Date()
            let merged = try RuleImporter.merge(incoming, into: base, groupID: "list", strategy: strategy)
            XCTAssertLessThan(Date().timeIntervalSince(start), 60, "\(strategy)")
            switch strategy {
            case .retainExisting:
                XCTAssertEqual(merged.rules.count, 150_000)
                XCTAssertEqual(merged.rules[75_000].id, "old-75000")
                XCTAssertEqual(merged.rules.last?.id, "new-149999")
            case .preferImported:
                XCTAssertEqual(merged.rules.count, 150_000)
                XCTAssertEqual(merged.rules[49_999].id, "old-49999")
                XCTAssertEqual(merged.rules[50_000].id, "new-50000")
            case .replaceGroup:
                XCTAssertEqual(merged.rules.count, 100_000)
                XCTAssertEqual(merged.rules.first?.id, "new-50000")
            }
        }
    }
}
