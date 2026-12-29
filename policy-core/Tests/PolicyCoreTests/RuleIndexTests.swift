import Foundation
import Testing
@testable import PolicyCore

/// `RuleIndex`: which rules are looked at for a flow. It may offer a rule that does not match, never leave out one that does. Without it
/// every connection walked every rule, which took 85 ms with a blocklist of 150,000 names.
struct RuleIndexTests {
    private static func rule(_ id: String, _ kind: DestinationKind?, _ values: [String] = [], _ change: (inout Rule) -> Void = { _ in }) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: kind.map { Destination($0, values.count == 1 ? values[0] : nil) })
        if values.count > 1 { rule.destination?.values = values }
        change(&rule)
        return rule
    }

    /// One rule of every kind of destination, names that nest, a rule with several names, and rules that are no filter rules.
    private static let rules = [
        rule("no-destination", nil), rule("any", .any), rule("domain", .domain, ["example.com"]), rule("subdomain", .domain, ["ads.example.com"]),
        rule("host", .host, ["ads.example.com"]), rule("list", .domain, ["example.com", "ads.example.com", "other.test"]),
        rule("international", .domain, ["bücher.example"]), rule("top-level", .domain, ["com"]), rule("ip", .ip, ["203.0.113.5"]),
        rule("cidr", .cidr, ["203.0.113.0/24"]), rule("local", .localNetwork), rule("multicast", .multicast), rule("broadcast", .broadcast),
        rule("bonjour", .bonjour), rule("same-domain", .domain, ["example.com"]),
        rule("hides", .domain, ["example.com"]) { $0.presentation = .hideFromMonitor }, rule("notifies", .domain, ["example.com"]) { $0.notify = true },
        rule("packet-filter", .any) { $0.bpfTarget = true }
    ]
    private static let names: [String?] = [
        nil, "example.com", "ads.example.com", "x.ads.example.com", "badexample.com", "com", "other.test", "xn--bcher-kva.example", "nothing.invalid",
        "example.com.", ""
    ]

    @Test("every filter rule that matches is a candidate, in rule-list order", arguments: names)
    func everyMatchingFilterRuleIsACandidateInOrder(name: String?) throws {
        let compiled = try PolicyValidator.validate(Policy(rules: Self.rules))
        let matcher = RuleMatcher(compiled: compiled)
        let candidates = compiled.index.filterCandidates(for: name)
        #expect(candidates == Array(Set(candidates)).sorted())
        for address in ["203.0.113.5", "192.168.1.4", "224.0.0.251", "255.255.255.255", "198.51.100.1"] {
            let flow = PolicyEngineTests().flow(address)
            let matching = compiled.policy.rules.indices.filter {
                matcher.isFilterRule(compiled.policy.rules[$0]) && matcher.destinationMatches(compiled.policy.rules[$0], flow, name: name)
            }
            #expect(Set(matching).isSubset(of: candidates), "\(address)")
        }
        #expect(candidates.allSatisfy { matcher.isFilterRule(compiled.policy.rules[$0]) })
    }

    @Test("a connection looks at the entries of its own name, not at the whole blocklist")
    func aConnectionLooksAtItsOwnNamesEntriesOnly() throws {
        var rules = (0..<20_000).map { number in Self.rule("entry-\(number)", .domain, ["ads\(number).example.net"]) { $0.groupID = "list" } }
        rules.append(Self.rule("mine", .any))
        let compiled = try PolicyValidator.validate(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(compiled.index.filterCandidates(for: "www.example.org") == [20_000])
        #expect(compiled.index.filterCandidates(for: "x.ads7.example.net") == [7, 20_000])
        #expect(compiled.index.filterCandidates(for: nil) == [20_000])
        #expect(compiled.index.presenting.isEmpty)
    }

    @Test("only rules that hide, notify or play a sound are presentation candidates")
    func onlyPresentingRulesArePresentationCandidates() throws {
        let compiled = try PolicyValidator.validate(Policy(rules: Self.rules))
        #expect(compiled.index.presenting.map { compiled.policy.rules[$0].id } == ["hides", "notifies"])
    }

    @Test("after rules are removed the others are still found at their new places")
    func afterRulesAreRemovedTheOthersAreStillFound() throws {
        var temporary = Self.rule("temporary", .domain, ["first.example"])
        temporary.lifetime = Lifetime(.untilRestart, token: "boot")
        var engine = try PolicyEngine(policy: Policy(rules: [temporary, Self.rule("kept", .domain, ["example.com"])], mode: .silentAllow))
        #expect(engine.apply(.restarted) == ["temporary"])
        #expect(engine.evaluate(PolicyEngineTests().flow()).ruleID == "kept")
    }
}
