import Foundation
import PolicyCore
import Testing

/// Two rules that stand for one choice, and those that only look like it.
struct RulePairTests {
    private let rules = RuleList([rule("a"), rule("a.second"), rule("b"), rule("lone.second")])
    private static let signed = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
    /// A second names the program by its signature, any other rule by its path.
    private static func rule(_ id: String, _ action: Action = .deny) -> Rule {
        var rule = Rule(id: id, action: action)
        rule.process = id.hasSuffix(RulePair.suffix) ? signed : IdentityPattern(path: "/opt/app")
        return rule
    }

    @Test("the second counts as part of the first only while the first is there")
    func onlyTheSecondOfTwoIsHidden() {
        #expect(rules.firsts.map(\.id) == ["a", "b", "lone.second"] && rules.shownCount == 3)
        #expect(rules.isSecond("a.second") && !rules.isSecond("lone.second") && !rules.isSecond("gone.second"))
    }

    private static let differences: [@Sendable (inout Rule) -> Void] = [
        { $0.action = .allow }, { $0.destination = Destination(.host, "a.example") }, { $0.enabled = false }, { $0.process = nil },
        { $0.process = IdentityPattern(path: "/opt/app") }, { $0.process = IdentityPattern(path: "/opt/other") },
        { $0.process = IdentityPattern(path: "/opt/other", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456") },
        { $0.process = IdentityPattern(codeIdentifier: "com.example.app") }, { $0.helper = IdentityPattern(path: "/opt/tool") }, { $0.userID = nil },
        { $0.userID = 502 }, { $0.direction = nil }, { $0.direction = .incoming }, { $0.transport = .udp }, { $0.protocolNumber = 47 },
        { $0.priority = RulePriority.extraHigh }, { $0.bpfTarget = true }
    ]
    @Test("nothing hides behind an ID: a rule that says something else is shown, and stays when the other goes", arguments: differences.indices)
    func anotherRuleIsShown(change: Int) {
        var (first, second) = (Self.rule("a"), Self.rule("a.second"))
        (first.userID, first.direction) = (501, .outgoing)
        (second.userID, second.direction) = (501, .outgoing)
        #expect(RuleList([first, second]).isSecond(second.id))
        Self.differences[change](&second)
        let both = RuleList([first, second])
        #expect(!both.isSecond(second.id) && both.shownCount == 2 && both.firsts.count == 2)
        #expect(both.withPartners([first.id]) == [first.id] && both.withPartners([second.id]) == [second.id])
        #expect(both.second(after: first) == nil)
    }

    @Test("a second for one person or direction only adds nothing to a first for all, and is part of it")
    func aNarrowerSecondIsNoRuleOfItsOwn() {
        var second = Self.rule("a.second")
        (second.userID, second.direction) = (501, .outgoing)
        #expect(RuleList([Self.rule("a"), second]).isSecond(second.id))
    }

    @Test("an import brings both or none, and completes a block that was by path only")
    func anImportDoesNotSplitThem() throws {
        func merged(_ old: [Rule], _ strategy: RuleImportStrategy = .retainExisting) throws -> RuleList {
            let policy = Policy(
                rules: old.map { rule in
                    var rule = rule
                    rule.groupID = "g"
                    return rule
                }, groups: [RuleGroup(id: "g")])
            return try RuleImporter.merge([Self.rule("a"), Self.rule("a.second")], into: policy, groupID: "g", strategy: strategy).rules
        }
        let edited = Self.rule("a", .allow)
        #expect(try merged([edited]).map(\.id) == ["a"], "the rule was edited since, and no half of the old one comes back")
        #expect(try merged([Self.rule("p")]).map(\.id) == ["p", "p.second"])
        #expect(try merged([Self.rule("p"), Self.rule("p.second")]).map(\.id) == ["p", "p.second"])
        for strategy in [RuleImportStrategy.preferImported, .replaceGroup] {
            let rules = try merged([edited], strategy)
            #expect(rules.map(\.id) == ["a", "a.second"] && rules.shownCount == 1)
        }
        var bySignature = Self.rule("q")
        bySignature.process = Self.signed
        let rules = try merged([bySignature])
        #expect(Set(rules.map(\.id)) == ["q", "a", "a.second"] && rules.shownCount == 2)
    }

    @Test("a lossless backup keeps the two together")
    func aBackupKeepsThePair() throws {
        let names = ProgramNames(path: "/opt/app", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", isTrusted: true)
        let pair = names.rules(from: Rule(id: "a", action: .deny))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let file = try LSBackup.export(
            Configuration(policy: Policy(rules: pair)), options: LSBackupExportOptions(exportDate: now, includeCloneExtensions: true))
        let back = try LSBackup.import(file.data, options: LSBackupImportOptions(now: now)).configuration.policy.rules
        #expect(back.map(\.id) == ["a", "a.second"] && back.firsts.count == 1)
        let signed = ProcessIdentity(path: "/tmp/app", codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", signatureTrusted: true)
        for process in [signed, ProcessIdentity(path: "/opt/app")] {
            var engine = try PolicyEngine(policy: Policy(rules: back, mode: .interactive))
            let flow = Flow(
                id: "f", process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443, timestamp: now)
            #expect(engine.evaluate(flow).action == .deny)
        }
    }

    @Test("either one brings the other along, once")
    func eitherBringsTheOther() {
        #expect(rules.withPartners(["a"]) == ["a", "a.second"])
        #expect(Set(rules.withPartners(["a.second", "a", "b"])) == ["a", "a.second", "b"])
        #expect(rules.withPartners(["a.second", "a", "b"]).count == 3)
        #expect(rules.withPartners(["lone.second", "gone"]) == ["lone.second", "gone"])
    }
}
