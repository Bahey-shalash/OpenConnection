import Foundation
import Testing
@testable import PolicyCore

/// Trackers that hide behind a site's own name through an alias (CNAME).
struct DNSAliasBlockingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let entry: Rule = {
        var rule = Rule(id: "entry", action: .deny, destination: Destination(.domain, "tracker.example"))
        rule.groupID = "list"
        return rule
    }()
    func list(_ exceptions: [ListException]? = nil) -> RuleGroup {
        var group = RuleGroup(id: "list", isBlocklist: true)
        group.exceptions = exceptions
        return group
    }
    func blocked(_ rules: [Rule], _ group: RuleGroup, aliases: [String], of name: String = "metrics.shop.example") throws -> String? {
        try DNSBlockMatcher(policy: Policy(rules: rules, groups: [group])).aliasDecision(aliases: aliases, of: name, process: nil, now: now)?.ruleID
    }

    @Test("a listed alias blocks the name, wherever it stands in the chain")
    func aListedAliasBlocksTheNameWhereverItStandsInTheChain() throws {
        #expect(try blocked([entry], list(), aliases: ["shop.tracker.example"]) == "entry")
        #expect(try blocked([entry], list(), aliases: ["edge.cdn.example", "SHOP.Tracker.example"]) == "entry")
    }
    @Test("aliases on no list are passed on")
    func aliasesOnNoListArePassedOn() throws {
        #expect(try blocked([entry], list(), aliases: ["edge.cdn.example", "nottracker.example"]) == nil)
        #expect(try blocked([entry], list(), aliases: []) == nil)
    }
    @Test("allowing the name asked for allows what it points to")
    func allowingTheNameAskedForAllowsWhatItPointsTo() throws {
        let allow = Rule(id: "allow", action: .allow, destination: Destination(.host, "metrics.shop.example"))
        #expect(try blocked([entry, allow], list(), aliases: ["shop.tracker.example"]) == nil)
        #expect(try blocked([entry, allow], list(), aliases: ["shop.tracker.example"], of: "other.shop.example") == "entry")
    }
    @Test("allowing the alias itself allows it for every name")
    func allowingTheAliasItselfAllowsItForEveryName() throws {
        let allow = Rule(id: "allow", action: .allow, destination: Destination(.domain, "tracker.example"))
        #expect(try blocked([entry, allow], list(), aliases: ["shop.tracker.example"]) == nil)
    }
    @Test("a list exception for the name or the alias keeps that list out", arguments: ["metrics.shop.example", "shop.tracker.example"])
    func aListExceptionForTheNameOrTheAliasKeepsThatListOut(name: String) throws {
        let exception = ListException(id: "e", name: name)
        #expect(try blocked([entry], list([exception]), aliases: ["shop.tracker.example"]) == nil)
    }
    @Test("another list still blocks the alias of a name one list has an exception for")
    func anotherListStillBlocksTheAlias() throws {
        var second = entry
        second.id = "second"
        second.groupID = "other"
        let exception = ListException(id: "e", name: "metrics.shop.example")
        let matcher = try DNSBlockMatcher(policy: Policy(rules: [entry, second], groups: [list([exception]), RuleGroup(id: "other", isBlocklist: true)]))
        let decision = matcher.aliasDecision(aliases: ["shop.tracker.example"], of: "metrics.shop.example", process: nil, now: now)
        #expect(decision == DNSBlockDecision(ruleID: "second", groupID: "other"))
    }
    @Test("a deny rule somebody wrote does not look behind an alias")
    func aDenyRuleSomebodyWroteDoesNotLookBehindAnAlias() throws {
        let deny = Rule(id: "own", action: .deny, destination: Destination(.domain, "cdn.example"))
        #expect(try blocked([entry, deny], list(), aliases: ["edge.cdn.example"]) == nil)
    }
    @Test("a list that is switched off blocks no alias")
    func aListThatIsSwitchedOffBlocksNoAlias() throws {
        var off = list()
        off.enabled = false
        #expect(try blocked([entry], off, aliases: ["shop.tracker.example"]) == nil)
    }
}
