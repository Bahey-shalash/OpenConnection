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
        #expect(decision == DNSBlockDecision(ruleID: "second", groupID: "other", alias: "shop.tracker.example"))
    }
    @Test("a deny rule blocks an alias like a list does, without any list in use")
    func aDenyRuleBlocksAnAlias() throws {
        let domain = Rule(id: "own", action: .deny, destination: Destination(.domain, "cdn.example"))
        let matcher = try DNSBlockMatcher(policy: Policy(rules: [domain], groups: []))
        let decision = matcher.aliasDecision(aliases: ["www.shop.other.example", "Edge.CDN.example"], of: "www.shop.example", process: nil, now: now)
        #expect(decision == DNSBlockDecision(ruleID: "own", groupID: nil, alias: "edge.cdn.example"))
        let host = Rule(id: "host", action: .deny, destination: Destination(.host, "edge.cdn.example"))
        #expect(try blocked([host], list(), aliases: ["edge.cdn.example"]) == "host")
        #expect(try blocked([host], list(), aliases: ["other.cdn.example"]) == nil)
    }
    @Test("a deny rule for one program blocks the alias for that program only")
    func aDenyRuleForOneProgramBlocksTheAliasForItOnly() throws {
        var deny = Rule(id: "own", action: .deny, destination: Destination(.domain, "cdn.example"))
        deny.process = IdentityPattern(path: "/usr/bin/curl")
        let matcher = try DNSBlockMatcher(policy: Policy(rules: [deny], groups: []))
        func ruleID(_ path: String?) -> String? {
            matcher.aliasDecision(aliases: ["edge.cdn.example"], of: "www.shop.example", process: path.map { ProcessIdentity(path: $0) }, now: now)?.ruleID
        }
        #expect(ruleID("/usr/bin/curl") == "own")
        #expect(ruleID("/usr/bin/nc") == nil)
        #expect(ruleID(nil) == nil)
    }
    @Test("allowing the site repairs it when its alias is denied by a rule")
    func allowingTheSiteRepairsItWhenItsAliasIsDenied() throws {
        let deny = Rule(id: "own", action: .deny, destination: Destination(.domain, "cdn.example"))
        let allow = Rule(id: "allow", action: .allow, destination: Destination(.domain, "shop.example"))
        #expect(try blocked([deny], list(), aliases: ["edge.cdn.example"]) == "own")
        #expect(try blocked([deny, allow], list(), aliases: ["edge.cdn.example"]) == nil)
    }
    @Test("a list that is switched off blocks no alias")
    func aListThatIsSwitchedOffBlocksNoAlias() throws {
        var off = list()
        off.enabled = false
        #expect(try blocked([entry], off, aliases: ["shop.tracker.example"]) == nil)
    }
}
