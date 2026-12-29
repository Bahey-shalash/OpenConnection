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
        rule("cidr", .cidr, ["203.0.113.0/24"]), rule("odd-cidr", .cidr, ["198.51.100.77/25"]), rule("everything", .cidr, ["0.0.0.0/0"]),
        rule("mapped", .cidr, ["::ffff:192.168.0.0/112"]), rule("sixes", .cidr, ["2001:db8::/33"]), rule("one-six", .ip, ["2001:DB8:0::5"]),
        rule("addresses", .ip, ["198.51.100.1", "203.0.113.5", "2001:db8::5"]), rule("range", .ip, ["203.0.113.1-203.0.113.9", "198.51.100.9"]),
        rule("local", .localNetwork), rule("multicast", .multicast), rule("broadcast", .broadcast),
        rule("bonjour", .bonjour), rule("same-domain", .domain, ["example.com"]),
        rule("hides", .domain, ["example.com"]) { $0.presentation = .hideFromMonitor }, rule("notifies", .domain, ["example.com"]) { $0.notify = true },
        rule("packet-filter", .any) { $0.bpfTarget = true }
    ]
    private static let names: [String?] = [
        nil, "example.com", "ads.example.com", "x.ads.example.com", "badexample.com", "com", "other.test", "xn--bcher-kva.example", "nothing.invalid",
        "example.com.", ""
    ]

    private static let addresses = [
        "203.0.113.5", "192.168.1.4", "224.0.0.251", "255.255.255.255", "198.51.100.1", "198.51.100.9", "198.51.100.127", "198.51.100.128",
        "::ffff:203.0.113.5", "2001:db8::5", "2001:db8:7fff::1", "2001:db8:8000::1", "ff02::fb", "not an address", ""
    ]

    @Test("every filter rule that matches is a candidate, in rule-list order", arguments: names)
    func everyMatchingFilterRuleIsACandidateInOrder(name: String?) throws {
        let compiled = try PolicyValidator.validate(Policy(rules: Self.rules))
        let matcher = RuleMatcher(compiled: compiled)
        for address in Self.addresses {
            let candidates = compiled.index.filterCandidates(for: name, at: address)
            #expect(candidates == Array(Set(candidates)).sorted())
            let flow = PolicyEngineTests().flow(address)
            let matching = compiled.policy.rules.indices.filter {
                matcher.isFilterRule(compiled.policy.rules[$0]) && matcher.destinationMatches(compiled.policy.rules[$0], flow, name: name)
            }
            #expect(Set(matching).isSubset(of: candidates), "\(address)")
            #expect(candidates.allSatisfy { matcher.isFilterRule(compiled.policy.rules[$0]) })
        }
    }

    @Test("a connection looks at the entries of its own name, not at the whole blocklist")
    func aConnectionLooksAtItsOwnNamesEntriesOnly() throws {
        var rules = (0..<20_000).map { number in Self.rule("entry-\(number)", .domain, ["ads\(number).example.net"]) { $0.groupID = "list" } }
        rules.append(Self.rule("mine", .any))
        let compiled = try PolicyValidator.validate(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(compiled.index.filterCandidates(for: "www.example.org", at: "203.0.113.5") == [20_000])
        #expect(compiled.index.filterCandidates(for: "x.ads7.example.net", at: "203.0.113.5") == [7, 20_000])
        #expect(compiled.index.filterCandidates(for: nil, at: "203.0.113.5") == [20_000])
        #expect(compiled.index.presenting.isEmpty)
    }

    /// The names had an index and the addresses had none: 65 ms per connection with 150,000 networks.
    @Test("a connection looks at the networks of its own address, not at the whole address list")
    func aConnectionLooksAtItsOwnNetworksOnly() throws {
        var rules = (0..<20_000).map { number in Self.rule("n\(number)", .cidr, ["10.\(number >> 8).\(number & 255).0/24"]) { $0.groupID = "list" } }
        rules.append(Self.rule("wide", .cidr, ["10.0.0.0/8"]))
        rules.append(Self.rule("range", .ip, ["10.0.0.1-10.0.0.9", "192.0.2.1"]))
        let compiled = try PolicyValidator.validate(Policy(rules: rules, groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(compiled.index.filterCandidates(for: nil, at: "10.0.7.1") == [7, 20_000, 20_001])
        #expect(compiled.index.filterCandidates(for: nil, at: "::ffff:10.0.7.1") == [7, 20_000, 20_001])
        #expect(compiled.index.filterCandidates(for: "www.example.org", at: "203.0.113.5") == [20_001])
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
