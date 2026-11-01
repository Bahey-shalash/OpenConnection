import Foundation
import Testing
@testable import PolicyCore

struct DNSBlockMatcherTests {
    static let safari = ProcessIdentity(
        path: "/Applications/Safari.app/Contents/MacOS/Safari", codeIdentifier: "com.apple.Safari", teamIdentifier: nil, signatureTrusted: nil,
        instanceID: "pid-1")
    static let curl = ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl", signatureTrusted: nil, instanceID: "pid-2")

    func deny(_ id: String, _ kind: DestinationKind, _ value: String, group: String? = nil) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(kind, value))
        rule.groupID = group
        return rule
    }
    func allow(_ id: String, _ kind: DestinationKind, _ value: String) -> Rule { Rule(id: id, action: .allow, destination: Destination(kind, value)) }
    func matcher(_ rules: [Rule], groups: [RuleGroup] = []) throws -> DNSBlockMatcher { try DNSBlockMatcher(policy: Policy(rules: rules, groups: groups)) }
    func blocked(_ matcher: DNSBlockMatcher, _ name: String, _ process: ProcessIdentity? = DNSBlockMatcherTests.safari) -> String? {
        matcher.decision(name: name, process: process, now: Date())?.ruleID
    }

    @Test("a domain rule matches itself and its subdomains", arguments: ["tracker.example", "a.b.TRACKER.example"])
    func domainRuleMatchesItselfAndItsSubdomains(name: String) throws {
        #expect(blocked(try matcher([deny("d", .domain, "Tracker.Example")]), name) == "d")
    }
    @Test(
        "a domain rule does not match a longer label, a shorter name, another suffix or a trailing dot",
        arguments: ["badtracker.example", "example", "tracker.example.org", "tracker.example."])
    func domainRuleDoesNotMatchALongerLabelAShorterNameAnotherSuffixOrATrailingDot(name: String) throws {
        // A trailing dot is a different key, as in the engine.
        #expect(blocked(try matcher([deny("d", .domain, "Tracker.Example")]), name) == nil)
    }
    @Test("an internationalised domain rule is matched in ACE form", arguments: ["xn--bcher-kva.example", "shop.BÜCHER.example"])
    func internationalisedDomainRuleIsMatchedInACEForm(name: String) throws {
        #expect(blocked(try matcher([deny("d", .domain, "bücher.example")]), name) == "d")
    }
    @Test("a host rule matches the exact name in any case", arguments: ["ads.example.com", "ADS.example.com"])
    func hostRuleMatchesTheExactNameInAnyCase(name: String) throws {
        #expect(blocked(try matcher([deny("h", .host, "ads.example.com")]), name) == "h")
    }
    @Test("a host rule does not match a subdomain or its parent", arguments: ["x.ads.example.com", "example.com"])
    func hostRuleDoesNotMatchASubdomainOrItsParent(name: String) throws {
        #expect(blocked(try matcher([deny("h", .host, "ads.example.com")]), name) == nil)
    }
    @Test(
        "a host beats a longer domain, which beats a shorter one, and list order breaks ties",
        arguments: [("x.ads.example.com", "host"), ("y.ads.example.com", "long"), ("www.example.com", "short")])
    func hostBeatsALongerDomainWhichBeatsAShorterOneAndListOrderBreaksTies(name: String, expected: String) throws {
        let m = try matcher([
            deny("short", .domain, "example.com"), deny("long", .domain, "ads.example.com"), deny("host", .host, "x.ads.example.com"),
            deny("dup", .domain, "ads.example.com")
        ])
        #expect(blocked(m, name) == expected)
    }
    @Test("a list of names is one rule")
    func aListOfNamesIsOneRule() throws {
        var rule = Rule(id: "multi", action: .deny, destination: Destination(.domain))
        rule.destination?.values = ["one.test", "two.test"]
        let m = try matcher([rule])
        #expect(blocked(m, "a.one.test") == "multi")
        #expect(blocked(m, "two.test") == "multi")
        #expect(blocked(m, "three.test") == nil)
    }
    @Test("a decision reports the group of the rule that blocked")
    func aDecisionReportsTheGroupOfTheRuleThatBlocked() throws {
        let m = try matcher([deny("e1", .domain, "telemetry.example", group: "list")], groups: [RuleGroup(id: "list", isBlocklist: true)])
        #expect(m.decision(name: "a.telemetry.example", process: nil, now: Date()) == DNSBlockDecision(ruleID: "e1", groupID: "list"))
    }

    // MARK: disabled entries and groups

    @Test("a disabled blocklist entry is skipped only for that exact suffix")
    func aDisabledBlocklistEntryIsSkippedOnlyForThatExactSuffix() throws {
        var group = RuleGroup(id: "list", isBlocklist: true)
        group.disabledDomains = ["sub.example.com"]
        group.disabledHosts = ["h.example.net"]
        let m = try matcher(
            [
                deny("sub", .domain, "sub.example.com", group: "list"), deny("top", .domain, "example.com", group: "list"),
                deny("host", .host, "h.example.net", group: "list"), deny("other", .host, "o.example.net", group: "list")
            ], groups: [group])
        // The disabled suffix is skipped but the shorter enabled one still blocks (spec row 9).
        #expect(blocked(m, "a.sub.example.com") == "top")
        #expect(blocked(m, "h.example.net") == nil)
        #expect(blocked(m, "o.example.net") == "other")
        var fully = RuleGroup(id: "list", isBlocklist: true)
        fully.disabledDomains = ["sub.example.com"]
        let only = try matcher([deny("sub", .domain, "sub.example.com", group: "list")], groups: [fully])
        #expect(blocked(only, "a.sub.example.com") == nil)
        #expect(only.isEmpty)
    }
    @Test("a disabled group, a disabled rule and a filter that is off block nothing")
    func aDisabledGroupADisabledRuleAndAFilterThatIsOffBlockNothing() throws {
        var off = RuleGroup(id: "list", isBlocklist: true)
        off.enabled = false
        #expect(blocked(try matcher([deny("a", .domain, "x.test", group: "list")], groups: [off]), "x.test") == nil)
        var disabled = deny("b", .domain, "y.test")
        disabled.enabled = false
        #expect(blocked(try matcher([disabled]), "y.test") == nil)
        let policy = Policy(rules: [deny("c", .domain, "z.test")], filterEnabled: false)
        #expect(try DNSBlockMatcher(policy: policy).decision(name: "z.test", process: nil, now: Date()) == nil)
    }
    @Test("a group disabled in the active profile does not block")
    func aGroupDisabledInTheActiveProfileDoesNotBlock() throws {
        var group = RuleGroup(id: "telemetry", isBlocklist: true)
        group.disabledInProfiles = ["work"]
        let configuration = Configuration(
            policy: Policy(rules: [deny("t", .domain, "telemetry.example", group: "telemetry")], groups: [group]),
            profiles: [Profile(id: "work", name: "Work"), Profile(id: "home", name: "Home")])
        #expect(try DNSBlockMatcher(policy: configuration.policy(forProfile: "work")).decision(name: "telemetry.example", process: nil, now: Date()) == nil)
        #expect(
            try DNSBlockMatcher(policy: configuration.policy(forProfile: "home")).decision(name: "telemetry.example", process: nil, now: Date())?.ruleID == "t")
        #expect(
            try DNSBlockMatcher(policy: configuration.policy(forProfile: nil)).decision(name: "telemetry.example", process: nil, now: Date())?.ruleID == "t")
    }
    @Test("an invalid policy throws as it does in the engine")
    func anInvalidPolicyThrowsAsItDoesInTheEngine() {
        #expect(throws: (any Error).self) { try matcher([deny("a", .domain, "x.test"), deny("a", .domain, "y.test")]) }
    }

    // MARK: allow exceptions

    @Test("an allow rule for the name keeps it resolvable")
    func anAllowRuleForTheNameKeepsItResolvable() throws {
        var group = RuleGroup(id: "list", isBlocklist: true)
        group.disabledHosts = []
        let m = try matcher(
            [deny("b", .domain, "example.com", group: "list"), allow("a", .host, "keep.example.com"), allow("dom", .domain, "cdn.example.com")], groups: [group]
        )
        #expect(blocked(m, "keep.example.com") == nil)
        #expect(blocked(m, "other.example.com") == "b")
        // A domain allow covers its subdomains too.
        #expect(blocked(m, "cdn.example.com") == nil)
        #expect(blocked(m, "x.cdn.example.com") == nil)
        // Host allow is exact only.
        #expect(blocked(m, "x.keep.example.com") == "b")
    }
    @Test("an allow for another process or with ports still keeps the name resolvable")
    func anAllowForAnotherProcessOrWithPortsStillKeepsTheNameResolvable() throws {
        var scoped = allow("scoped", .domain, "example.com")
        scoped.process = IdentityPattern(path: "/usr/bin/curl")
        var ported = allow("ported", .host, "p.example.com")
        ported.ports = [PortRange(443)]
        let m = try matcher([deny("b", .domain, "example.com"), scoped, ported])
        #expect(blocked(m, "www.example.com", Self.safari) == nil)
        #expect(blocked(m, "p.example.com", Self.safari) == nil)
    }
    @Test("an allow with another destination, a disabled one or an expired one keeps nothing resolvable")
    func anAllowWithAnotherDestinationADisabledOneOrAnExpiredOneKeepsNothingResolvable() throws {
        var disabled = allow("off", .domain, "example.com")
        disabled.enabled = false
        var expired = allow("old", .domain, "example.com")
        expired.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 10))
        let anyAllow = Rule(id: "any", action: .allow, destination: Destination(.any))
        let ip = allow("ip", .ip, "203.0.113.5")
        let m = try matcher([deny("b", .domain, "example.com"), disabled, expired, anyAllow, ip])
        #expect(m.decision(name: "example.com", process: nil, now: Date(timeIntervalSince1970: 100))?.ruleID == "b")
        // Before its deadline the allow does count.
        #expect(m.decision(name: "example.com", process: nil, now: Date(timeIntervalSince1970: 5)) == nil)
    }

    // MARK: restrictions that cannot be decided from a DNS query

    /// One rule per restriction a DNS query cannot decide, each on its own name, plus an outgoing rule that can be decided.
    private func restrictedRulesMatcher() throws -> DNSBlockMatcher {
        var ports = deny("ports", .domain, "p.test")
        ports.ports = [PortRange(443)]
        var tcp = deny("tcp", .domain, "t.test")
        tcp.transport = .tcp
        var proto = deny("proto", .domain, "n.test")
        proto.protocolNumber = 47
        var incoming = deny("in", .domain, "i.test")
        incoming.direction = .incoming
        var helper = deny("helper", .domain, "h.test")
        helper.helper = IdentityPattern(path: "/usr/bin/curl")
        var profile = deny("profile", .domain, "pr.test")
        profile.profileID = "work"
        var outgoing = deny("out", .domain, "o.test")
        outgoing.direction = .outgoing
        return try matcher([ports, tcp, proto, incoming, helper, profile, outgoing])
    }
    @Test(
        "a rule with ports, transport, protocol, incoming direction, helper or profile does not block",
        arguments: ["p.test", "t.test", "n.test", "i.test", "h.test", "pr.test"])
    func ruleWithPortsTransportProtocolIncomingDirectionHelperOrProfileDoesNotBlock(name: String) throws {
        #expect(blocked(try restrictedRulesMatcher(), name) == nil)
    }
    @Test("an outgoing rule still blocks")
    func outgoingRuleStillBlocks() throws {
        #expect(blocked(try restrictedRulesMatcher(), "o.test") == "out")
    }
    @Test("ask rules and presentation rules do not block")
    func askRulesAndPresentationRulesDoNotBlock() throws {
        var ask = deny("ask", .domain, "a.test")
        ask.action = .ask
        var hide = deny("hide", .domain, "h.test")
        hide.presentation = .hideFromMonitor
        var bpf = deny("bpf", .domain, "b.test")
        bpf.bpfTarget = true
        #expect(try matcher([ask, hide, bpf]).isEmpty)
    }
    @Test("a process scoped rule applies to the querying process only")
    func aProcessScopedRuleAppliesToTheQueryingProcessOnly() throws {
        var rule = deny("safari-only", .domain, "social.example")
        rule.process = IdentityPattern(path: Self.safari.path)
        var team = deny("team", .domain, "team.example")
        team.process = IdentityPattern(teamIdentifier: "TEAM123")
        let m = try matcher([rule, team, deny("all", .domain, "all.example")])
        #expect(blocked(m, "social.example", Self.safari) == "safari-only")
        #expect(blocked(m, "social.example", Self.curl) == nil)
        #expect(blocked(m, "social.example", nil) == nil)
        #expect(blocked(m, "team.example", Self.safari) == nil)
        var signed = Self.safari
        signed.teamIdentifier = "TEAM123"
        #expect(blocked(m, "team.example", signed) == "team")
        // A rule without a process pattern blocks every process, and an unknown one too.
        #expect(blocked(m, "all.example", Self.curl) == "all")
        #expect(blocked(m, "all.example", nil) == "all")
        // The process-scoped rule loses to nothing: another process falls back to the unscoped rule when both match.
        let both = try matcher([rule, deny("fallback", .domain, "example")])
        #expect(blocked(both, "social.example", Self.curl) == "fallback")
    }
    @Test("a user scoped rule applies to that user only")
    func aUserScopedRuleAppliesToThatUserOnly() throws {
        var rule = deny("u", .domain, "u.test")
        rule.userID = 501
        let m = try matcher([rule])
        #expect(m.decision(name: "u.test", process: nil, userID: 501, now: Date())?.ruleID == "u")
        #expect(m.decision(name: "u.test", process: nil, userID: 502, now: Date()) == nil)
        #expect(m.decision(name: "u.test", process: nil, now: Date()) == nil)
    }
    @Test("a lifetime rule blocks only while its date, process or boot holds")
    func aLifetimeRuleBlocksOnlyWhileItsDateProcessOrBootHolds() throws {
        var dated = deny("dated", .domain, "d.test")
        dated.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 100))
        var once = deny("once", .domain, "o.test")
        once.lifetime = Lifetime(.once)
        var quit = deny("quit", .domain, "q.test")
        quit.lifetime = Lifetime(.untilProcessExit, token: "pid-1")
        var restart = deny("restart", .domain, "r.test")
        restart.lifetime = Lifetime(.untilRestart, token: "boot:1")
        let m = try matcher([dated, once, quit, restart])
        #expect(m.decision(name: "d.test", process: nil, now: Date(timeIntervalSince1970: 100))?.ruleID == "dated")
        #expect(m.decision(name: "d.test", process: nil, now: Date(timeIntervalSince1970: 101)) == nil)
        #expect(m.decision(name: "o.test", process: nil, now: Date()) == nil)
        #expect(blocked(m, "q.test", Self.safari) == "quit")
        #expect(blocked(m, "q.test", Self.curl) == nil)
        #expect(blocked(m, "q.test", nil) == nil)
        #expect(m.decision(name: "r.test", process: nil, now: Date(), bootID: "boot:1")?.ruleID == "restart")
        #expect(m.decision(name: "r.test", process: nil, now: Date(), bootID: "boot:2") == nil)
        #expect(m.decision(name: "r.test", process: nil, now: Date()) == nil)
    }
    @Test("a large list is looked up by suffix")
    func aLargeListIsLookedUpBySuffix() throws {
        let rules = (0..<20_000).map { deny("r\($0)", .domain, "d\($0).example") }
        let m = try matcher(rules)
        #expect(m.blockingNameCount == 20_000)
        #expect(blocked(m, "www.d19999.example") == "r19999")
        #expect(blocked(m, "d20000.example") == nil)
        #expect(DNSBlockMatcher.suffixes(of: "a.b.com") == ["a.b.com", "b.com", "com"])
        #expect(DNSBlockMatcher.suffixes(of: "a.b.com.") == ["a.b.com.", "b.com.", "com."])
    }
}
