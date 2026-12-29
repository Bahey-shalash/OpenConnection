import Foundation
import Testing
@testable import PolicyCore

/// What an explanation is made of: the decision without side effects, the decision without a rule or its list, and the names of both.
struct PolicyExplanationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func rule(_ id: String, _ action: Action, _ destination: Destination?, group: String? = nil) -> Rule {
        var rule = Rule(id: id, action: action, destination: destination)
        rule.groupID = group
        return rule
    }
    private func engine(_ extra: [Rule] = []) throws -> PolicyEngine {
        var list = RuleGroup(id: "ads", isBlocklist: true, name: "Ads")
        list.exceptions = [ListException(id: "ok", name: "ok.ads.example"), ListException(id: "old", name: "old.ads.example", expiresAt: now)]
        let rules = [
            rule("a-parent", .deny, Destination(.domain, "ads.example"), group: "ads"),
            rule("a-exact", .deny, Destination(.host, "x.ads.example"), group: "ads"),
            rule("b-parent", .deny, Destination(.domain, "ads.example"), group: "more")
        ]
        return try PolicyEngine(policy: Policy(rules: rules + extra, groups: [list, RuleGroup(id: "more", isBlocklist: true)], mode: .silentAllow))
    }
    private func flow(_ name: String) -> Flow {
        Flow(
            id: "f", process: ProcessIdentity(path: "/bin/app"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "198.51.100.1",
            remotePort: 443, verifiedHostnames: [name], timestamp: now)
    }

    @Test("leaving a list's entry out leaves the whole list out, and names the next blocker on both paths")
    func leavingAnEntryOutLeavesItsListOut() throws {
        let engine = try engine()
        let dns = DNSBlockMatcher(engine: engine)
        let winner = try #require(engine.preview(flow("x.ads.example")).ruleID.flatMap(engine.explain(ruleID:)))
        #expect(winner.isBlocklist)
        let omission = RuleOmission(of: try #require(engine.explain(ruleID: "a-exact")))
        #expect(engine.preview(flow("x.ads.example"), leavingOut: omission).ruleID == "b-parent")
        let lookup = dns.decision(
            name: "x.ads.example", process: nil, userID: 501, now: now, bootID: nil, loginSessionID: nil, leavingOut: omission)
        #expect(lookup?.ruleID == "b-parent")
    }

    @Test("a rule of the user's is left out alone, not with its group")
    func aRuleIsLeftOutAlone() throws {
        let engine = try PolicyEngine(
            policy: Policy(
                rules: [
                    rule("one", .deny, Destination(.host, "a.example"), group: "mine"), rule("two", .deny, Destination(.domain, "a.example"), group: "mine")
                ], groups: [RuleGroup(id: "mine", name: "Mine")], mode: .silentAllow))
        #expect(engine.preview(flow("a.example")).ruleID == "one")
        let omission = RuleOmission(of: try #require(engine.explain(ruleID: "one")))
        #expect(engine.preview(flow("a.example"), leavingOut: omission).ruleID == "two")
    }

    @Test("a preview does not use a once-rule up")
    func aPreviewDoesNotUseAOnceRuleUp() throws {
        var once = rule("once", .allow, Destination(.host, "once.example"))
        once.lifetime = Lifetime(.once)
        var engine = try PolicyEngine(policy: Policy(rules: [once], mode: .silentDeny))
        #expect(engine.preview(flow("once.example")).action == .allow)
        #expect(engine.preview(flow("once.example")).action == .allow)
        #expect(engine.evaluate(flow("once.example")).action == .allow)
        #expect(engine.preview(flow("once.example")).action == .deny)
    }

    @Test("a rule is explained with its list and its destination as written")
    func aRuleIsExplainedWithItsList() throws {
        var several = Destination(.host)
        several.values = ["a.example", "b.example"]
        let engine = try engine([rule("all", .allow, nil), rule("many", .allow, several)])
        let entry = ExplainedRule(ruleID: "a-parent", action: .deny, groupID: "ads", groupName: "Ads", isBlocklist: true, destination: "ads.example")
        #expect(engine.explain(ruleID: "a-parent") == entry)
        #expect(engine.explain(ruleID: "all") == ExplainedRule(ruleID: "all", action: .allow))
        #expect(engine.explain(ruleID: "many")?.destination == "a.example, b.example")
        #expect(engine.explain(ruleID: "missing") == nil)
    }

    @Test("only the exceptions that hold are named")
    func onlyTheExceptionsThatHoldAreNamed() throws {
        let engine = try engine()
        #expect(engine.exceptions(for: "OK.ads.example.", at: now).map(\.exception.id) == ["ok"])
        #expect(engine.exceptions(for: "ok.ads.example", at: now).map(\.groupName) == ["Ads"])
        #expect(engine.exceptions(for: "old.ads.example", at: now).isEmpty)
        #expect(engine.exceptions(for: "old.ads.example", at: now.addingTimeInterval(-1)).map(\.exception.id) == ["old"])
    }
}
