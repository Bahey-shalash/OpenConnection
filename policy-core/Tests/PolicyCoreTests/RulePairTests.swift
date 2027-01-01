import Foundation
import PolicyCore
import Testing

/// Two rules that stand for one choice, by their IDs alone.
struct RulePairTests {
    private let rules = RuleList(["a", "a.second", "b", "lone.second"].map { Rule(id: $0, action: .deny) })

    @Test("the second counts as part of the first only while the first is there")
    func onlyTheSecondOfTwoIsHidden() {
        #expect(rules.firsts.map(\.id) == ["a", "b", "lone.second"] && rules.shownCount == 3)
        #expect(rules.isSecond("a.second") && !rules.isSecond("lone.second") && !rules.isSecond("gone.second"))
    }

    @Test("nothing hides behind an ID: a rule that says something else is shown", arguments: 0..<3)
    func anotherRuleIsShown(change: Int) {
        var second = Rule(id: "a.second", action: .deny)
        switch change {
        case 0: second.action = .allow
        case 1: second.destination = Destination(.host, "a.example")
        default: second.enabled = false
        }
        let both = RuleList([Rule(id: "a", action: .deny), second])
        #expect(!both.isSecond(second.id) && both.shownCount == 2)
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
