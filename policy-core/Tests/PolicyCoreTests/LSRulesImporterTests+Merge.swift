import Foundation
import Testing
@testable import PolicyCore

/// `LSRulesImporter.apply`: merging an imported group into a policy with the three strategies.
extension LSRulesImporterTests {
    private static let file =
        #"{"name": "Mine", "description": "d", "rules": [{"process": "any", "remote-domains": "a.example", "action": "deny"}, {"process": "any", "#
        + #""remote-domains": "b.example", "action": "deny"}]}"#

    @Test("a merge with each strategy keeps the documented behaviour")
    func aMergeWithEachStrategyKeepsTheDocumentedBehaviour() throws {
        let imported = try LSRulesFixture.importText(Self.file, LSRulesFixture.options("g"))
        var existingEquivalent = imported.rules[0]
        existingEquivalent.id = "legacy-id"
        existingEquivalent.enabled = false
        var stale = Rule(id: "stale", action: .allow, destination: Destination(.domain, "old.example"))
        stale.groupID = "g"
        var unrelated = Rule(id: "unrelated", action: .allow)
        unrelated.groupID = "other"
        let base = Policy(rules: [existingEquivalent, stale, unrelated], groups: [RuleGroup(id: "g"), RuleGroup(id: "other")])

        let retained = try LSRulesImporter.apply(imported, to: base, strategy: .retainExisting)
        #expect(retained.rules.first { $0.id == "legacy-id" }?.enabled == false, "retain keeps the existing rule and its disabled state")
        #expect(!(retained.rules.contains { $0.id == imported.rules[0].id }))
        #expect(retained.rules.contains { $0.id == imported.rules[1].id })
        #expect(retained.rules.contains { $0.id == "stale" })
        #expect(retained.groups?.first { $0.id == "g" }?.name == "Mine", "an unnamed group takes the file's name")

        let preferred = try LSRulesImporter.apply(imported, to: base, strategy: .preferImported)
        #expect(!(preferred.rules.contains { $0.id == "legacy-id" }))
        #expect(preferred.rules.first { $0.id == imported.rules[0].id }?.enabled == nil, "prefer-imported takes the imported (enabled) state")
        #expect(preferred.rules.contains { $0.id == "stale" })

        let replaced = try LSRulesImporter.apply(imported, to: base, strategy: .replaceGroup)
        #expect(Set(replaced.rules.map(\.id)) == Set(imported.rules.map(\.id) + ["unrelated"]))
        #expect(replaced.groups?.count == 2)
    }

    @Test("importing a file twice changes nothing and its disabled rules stay disabled", arguments: ["retainExisting", "preferImported", "replaceGroup"])
    func importingAFileTwiceChangesNothingAndItsDisabledRulesStayDisabled(name: String) throws {
        let strategy = try #require(RuleImportStrategy(rawValue: name))
        let imported = try LSRulesFixture.importText(
            Self.file.replacingOccurrences(of: #""action": "deny"}, {"process""#, with: #""action": "deny", "disabled": true}, {"process""#),
            LSRulesFixture.options("g"))
        let once = try LSRulesImporter.apply(imported, to: Policy(rules: []), strategy: strategy)
        let twice = try LSRulesImporter.apply(imported, to: once, strategy: strategy)
        #expect(once.rules.map(LSRulesFixture.canonical) == twice.rules.map(LSRulesFixture.canonical))
        #expect(twice.rules.filter { $0.enabled == false }.count == 1)
    }

    @Test("a blocklist group and an ordinary group do not mix")
    func aBlocklistGroupAndAnOrdinaryGroupDoNotMix() throws {
        let imported = try LSRulesFixture.importText(Self.file, LSRulesFixture.options("g"))
        #expect(throws: (any Error).self) {
            try LSRulesImporter.apply(imported, to: Policy(rules: [], groups: [RuleGroup(id: "g", isBlocklist: true)]), strategy: .retainExisting)
        }
    }

    @Test("an imported disabled rule stays disabled in the engine")
    func anImportedDisabledRuleStaysDisabledInTheEngine() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "any", "remote": "any", "action": "deny", "disabled": true}]}"#, LSRulesFixture.options("g"))
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        #expect(engine.evaluate(LSRulesFixture.flow()).action == .allow, "a disabled rule never matches")
    }
}
