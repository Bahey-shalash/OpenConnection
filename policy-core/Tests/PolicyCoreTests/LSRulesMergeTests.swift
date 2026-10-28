import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesMergeTests: XCTestCase {
    private let file =
        #"{"name": "Mine", "description": "d", "rules": [{"process": "any", "remote-domains": "a.example", "action": "deny"}, {"process": "any", "#
        + #""remote-domains": "b.example", "action": "deny"}]}"#

    func testThreeStrategiesKeepTheDocumentedBehavior() throws {
        let imported = try LSRulesFixture.importText(file, LSRulesFixture.options("g"))
        var existingEquivalent = imported.rules[0]
        existingEquivalent.id = "legacy-id"
        existingEquivalent.enabled = false
        var stale = Rule(id: "stale", action: .allow, destination: Destination(.domain, "old.example"))
        stale.groupID = "g"
        var unrelated = Rule(id: "unrelated", action: .allow)
        unrelated.groupID = "other"
        let base = Policy(rules: [existingEquivalent, stale, unrelated], groups: [RuleGroup(id: "g"), RuleGroup(id: "other")])

        let retained = try LSRulesImporter.apply(imported, to: base, strategy: .retainExisting)
        XCTAssertEqual(retained.rules.first { $0.id == "legacy-id" }?.enabled, false, "retain keeps the existing rule and its disabled state")
        XCTAssertFalse(retained.rules.contains { $0.id == imported.rules[0].id })
        XCTAssertTrue(retained.rules.contains { $0.id == imported.rules[1].id })
        XCTAssertTrue(retained.rules.contains { $0.id == "stale" })
        XCTAssertEqual(retained.groups?.first { $0.id == "g" }?.name, "Mine", "an unnamed group takes the file's name")

        let preferred = try LSRulesImporter.apply(imported, to: base, strategy: .preferImported)
        XCTAssertFalse(preferred.rules.contains { $0.id == "legacy-id" })
        XCTAssertNil(preferred.rules.first { $0.id == imported.rules[0].id }?.enabled, "prefer-imported takes the imported (enabled) state")
        XCTAssertTrue(preferred.rules.contains { $0.id == "stale" })

        let replaced = try LSRulesImporter.apply(imported, to: base, strategy: .replaceGroup)
        XCTAssertEqual(Set(replaced.rules.map(\.id)), Set(imported.rules.map(\.id) + ["unrelated"]))
        XCTAssertEqual(replaced.groups?.count, 2)
    }

    func testReimportIsIdempotentAndAFileWithDisabledRulesKeepsThatState() throws {
        let imported = try LSRulesFixture.importText(
            file.replacingOccurrences(of: #""action": "deny"}, {"process""#, with: #""action": "deny", "disabled": true}, {"process""#),
            LSRulesFixture.options("g"))
        for strategy in [RuleImportStrategy.retainExisting, .preferImported, .replaceGroup] {
            let once = try LSRulesImporter.apply(imported, to: Policy(rules: []), strategy: strategy)
            let twice = try LSRulesImporter.apply(imported, to: once, strategy: strategy)
            XCTAssertEqual(once.rules.map(LSRulesFixture.canonical), twice.rules.map(LSRulesFixture.canonical), "\(strategy)")
            XCTAssertEqual(twice.rules.filter { $0.enabled == false }.count, 1)
        }
    }

    func testBlocklistAndOrdinaryGroupsDoNotMix() throws {
        let imported = try LSRulesFixture.importText(file, LSRulesFixture.options("g"))
        XCTAssertThrowsError(
            try LSRulesImporter.apply(imported, to: Policy(rules: [], groups: [RuleGroup(id: "g", isBlocklist: true)]), strategy: .retainExisting))
    }

    func testImportedDisabledRuleRemainsDisabledInTheEngine() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote": "any", "action": "deny", "disabled": true}]}"#, LSRulesFixture.options("g"))
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow()).action, .allow, "a disabled rule never matches")
    }
}
