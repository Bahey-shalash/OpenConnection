import Foundation
import Testing
@testable import PolicyCore

struct RuleImporterTests {
    @Test("the three merge strategies keep, replace or empty the group and preserve user state")
    func threeMergeStrategiesKeepReplaceOrEmptyTheGroupAndPreserveUserState() throws {
        var existing = Rule(id: "old", action: .deny, destination: Destination(.domain, "example.com"))
        existing.enabled = false
        existing.groupID = "list"
        var other = Rule(id: "other", action: .allow)
        other.groupID = "other-group"
        let incoming = Rule(id: "new", action: .deny, destination: Destination(.domain, "example.com"))
        let policy = Policy(rules: [existing, other], groups: [RuleGroup(id: "list"), RuleGroup(id: "other-group")])
        let retained = try RuleImporter.merge([incoming], into: policy, groupID: "list", strategy: .retainExisting)
        #expect(retained.rules.first?.id == "old")
        #expect(retained.rules.first?.enabled == false)
        let preferred = try RuleImporter.merge([incoming], into: policy, groupID: "list", strategy: .preferImported)
        #expect(!preferred.rules.contains { $0.id == "old" })
        #expect(preferred.rules.contains { $0.id == "new" && $0.enabled == nil })
        let replaced = try RuleImporter.merge([], into: policy, groupID: "list", strategy: .replaceGroup)
        #expect(replaced.rules.map(\.id) == ["other"])
    }

    /// The IDs of an imported file are made from its content, so a second import brings the ID of the rule that was edited meanwhile.
    @Test("importing a file again after one of its rules was edited keeps the edit, or takes the file's rule when that is preferred")
    func importingAFileAgainAfterAnEditWorks() throws {
        let file = [
            Rule(id: "a", action: .deny, destination: Destination(.domain, "a.example")),
            Rule(id: "b", action: .deny, destination: Destination(.domain, "b.example"))
        ]
        let empty = Policy(rules: [Rule(id: "mine", action: .ask)], groups: [RuleGroup(id: "list")])
        var policy = try RuleImporter.merge(file, into: empty, groupID: "list", strategy: .retainExisting)
        policy.rules[1].action = .allow
        #expect(try RuleImporter.merge(file, into: policy, groupID: "list", strategy: .retainExisting).rules.map(\.action) == [.ask, .allow, .deny])
        let preferred = try RuleImporter.merge(file, into: policy, groupID: "list", strategy: .preferImported).rules
        #expect(preferred.map(\.id) == ["mine", "a", "b"])
        #expect(preferred.map(\.action) == [.ask, .deny, .deny])
    }

    @Test("a merge into a missing group or onto an ID of another group is refused")
    func mergeIntoAMissingGroupOrOntoAnIDOfAnotherGroupIsRefused() {
        var existing = Rule(id: "old", action: .deny, destination: Destination(.domain, "example.com"))
        existing.groupID = "list"
        var other = Rule(id: "other", action: .allow)
        other.groupID = "other-group"
        let incoming = Rule(id: "new", action: .deny, destination: Destination(.domain, "example.com"))
        let policy = Policy(rules: [existing, other], groups: [RuleGroup(id: "list"), RuleGroup(id: "other-group")])
        #expect(throws: (any Error).self) { try RuleImporter.merge([incoming], into: policy, groupID: "missing", strategy: .replaceGroup) }
        var collision = incoming
        collision.id = "other"
        #expect(throws: (any Error).self) { try RuleImporter.merge([collision], into: policy, groupID: "list", strategy: .preferImported) }
    }
}
