import Foundation
import XCTest
@testable import PolicyCore

final class DNSBlockMatcherTests: XCTestCase {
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

    func testDomainRuleMatchesItselfAndSubdomainsOnLabelBoundary() throws {
        let m = try matcher([deny("d", .domain, "Tracker.Example")])
        XCTAssertEqual(blocked(m, "tracker.example"), "d")
        XCTAssertEqual(blocked(m, "a.b.TRACKER.example"), "d")
        XCTAssertNil(blocked(m, "badtracker.example"))
        XCTAssertNil(blocked(m, "example"))
        XCTAssertNil(blocked(m, "tracker.example.org"))
        // A trailing dot is a different key, as in the engine.
        XCTAssertNil(blocked(m, "tracker.example."))
    }
    func testIDNIsMatchedInAceForm() throws {
        let m = try matcher([deny("d", .domain, "bücher.example")])
        XCTAssertEqual(blocked(m, "xn--bcher-kva.example"), "d")
        XCTAssertEqual(blocked(m, "shop.BÜCHER.example"), "d")
    }
    func testHostRuleIsExact() throws {
        let m = try matcher([deny("h", .host, "ads.example.com")])
        XCTAssertEqual(blocked(m, "ads.example.com"), "h")
        XCTAssertEqual(blocked(m, "ADS.example.com"), "h")
        XCTAssertNil(blocked(m, "x.ads.example.com"))
        XCTAssertNil(blocked(m, "example.com"))
    }
    func testHostBeatsLongerDomainWhichBeatsShorterAndListOrderBreaksTies() throws {
        let m = try matcher([
            deny("short", .domain, "example.com"), deny("long", .domain, "ads.example.com"), deny("host", .host, "x.ads.example.com"),
            deny("dup", .domain, "ads.example.com")
        ])
        XCTAssertEqual(blocked(m, "x.ads.example.com"), "host")
        XCTAssertEqual(blocked(m, "y.ads.example.com"), "long")
        XCTAssertEqual(blocked(m, "www.example.com"), "short")
    }
    func testNameListsAreOneRule() throws {
        var rule = Rule(id: "multi", action: .deny, destination: Destination(.domain))
        rule.destination?.values = ["one.test", "two.test"]
        let m = try matcher([rule])
        XCTAssertEqual(blocked(m, "a.one.test"), "multi")
        XCTAssertEqual(blocked(m, "two.test"), "multi")
        XCTAssertNil(blocked(m, "three.test"))
    }
    func testReportsGroup() throws {
        let m = try matcher([deny("e1", .domain, "telemetry.example", group: "list")], groups: [RuleGroup(id: "list", isBlocklist: true)])
        XCTAssertEqual(m.decision(name: "a.telemetry.example", process: nil, now: Date()), DNSBlockDecision(ruleID: "e1", groupID: "list"))
    }

    // MARK: disabled entries and groups

    func testDisabledBlocklistEntriesAreSkippedOnlyForThatExactSuffix() throws {
        var group = RuleGroup(id: "list", isBlocklist: true)
        group.disabledDomains = ["sub.example.com"]
        group.disabledHosts = ["h.example.net"]
        let m = try matcher(
            [
                deny("sub", .domain, "sub.example.com", group: "list"), deny("top", .domain, "example.com", group: "list"),
                deny("host", .host, "h.example.net", group: "list"), deny("other", .host, "o.example.net", group: "list")
            ], groups: [group])
        // The disabled suffix is skipped but the shorter enabled one still blocks (spec row 9).
        XCTAssertEqual(blocked(m, "a.sub.example.com"), "top")
        XCTAssertNil(blocked(m, "h.example.net"))
        XCTAssertEqual(blocked(m, "o.example.net"), "other")
        var fully = RuleGroup(id: "list", isBlocklist: true)
        fully.disabledDomains = ["sub.example.com"]
        let only = try matcher([deny("sub", .domain, "sub.example.com", group: "list")], groups: [fully])
        XCTAssertNil(blocked(only, "a.sub.example.com"))
        XCTAssertTrue(only.isEmpty)
    }
    func testDisabledGroupDisabledRuleAndFilterOff() throws {
        var off = RuleGroup(id: "list", isBlocklist: true)
        off.enabled = false
        XCTAssertNil(blocked(try matcher([deny("a", .domain, "x.test", group: "list")], groups: [off]), "x.test"))
        var disabled = deny("b", .domain, "y.test")
        disabled.enabled = false
        XCTAssertNil(blocked(try matcher([disabled]), "y.test"))
        let policy = Policy(rules: [deny("c", .domain, "z.test")], filterEnabled: false)
        XCTAssertNil(try DNSBlockMatcher(policy: policy).decision(name: "z.test", process: nil, now: Date()))
    }
    func testGroupDisabledInActiveProfileDoesNotBlock() throws {
        var group = RuleGroup(id: "telemetry", isBlocklist: true)
        group.disabledInProfiles = ["work"]
        let configuration = Configuration(
            policy: Policy(rules: [deny("t", .domain, "telemetry.example", group: "telemetry")], groups: [group]),
            profiles: [Profile(id: "work", name: "Work"), Profile(id: "home", name: "Home")])
        XCTAssertNil(try DNSBlockMatcher(policy: configuration.policy(forProfile: "work")).decision(name: "telemetry.example", process: nil, now: Date()))
        XCTAssertEqual(
            try DNSBlockMatcher(policy: configuration.policy(forProfile: "home")).decision(name: "telemetry.example", process: nil, now: Date())?.ruleID, "t")
        XCTAssertEqual(
            try DNSBlockMatcher(policy: configuration.policy(forProfile: nil)).decision(name: "telemetry.example", process: nil, now: Date())?.ruleID, "t")
    }
    func testInvalidPolicyThrowsLikeTheEngine() {
        XCTAssertThrowsError(try matcher([deny("a", .domain, "x.test"), deny("a", .domain, "y.test")]))
    }

    // MARK: allow exceptions

    func testAllowRuleForTheNameKeepsItResolvable() throws {
        var group = RuleGroup(id: "list", isBlocklist: true)
        group.disabledHosts = []
        let m = try matcher(
            [deny("b", .domain, "example.com", group: "list"), allow("a", .host, "keep.example.com"), allow("dom", .domain, "cdn.example.com")], groups: [group]
        )
        XCTAssertNil(blocked(m, "keep.example.com"))
        XCTAssertEqual(blocked(m, "other.example.com"), "b")
        // A domain allow covers its subdomains too.
        XCTAssertNil(blocked(m, "cdn.example.com"))
        XCTAssertNil(blocked(m, "x.cdn.example.com"))
        // Host allow is exact only.
        XCTAssertEqual(blocked(m, "x.keep.example.com"), "b")
    }
    func testAllowForAnotherProcessOrWithPortsStillCounts() throws {
        var scoped = allow("scoped", .domain, "example.com")
        scoped.process = IdentityPattern(path: "/usr/bin/curl")
        var ported = allow("ported", .host, "p.example.com")
        ported.ports = [PortRange(443)]
        let m = try matcher([deny("b", .domain, "example.com"), scoped, ported])
        XCTAssertNil(blocked(m, "www.example.com", Self.safari))
        XCTAssertNil(blocked(m, "p.example.com", Self.safari))
    }
    func testAllowsWithOtherDestinationsOrDisabledOrExpiredDoNotCount() throws {
        var disabled = allow("off", .domain, "example.com")
        disabled.enabled = false
        var expired = allow("old", .domain, "example.com")
        expired.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 10))
        let anyAllow = Rule(id: "any", action: .allow, destination: Destination(.any))
        let ip = allow("ip", .ip, "203.0.113.5")
        let m = try matcher([deny("b", .domain, "example.com"), disabled, expired, anyAllow, ip])
        XCTAssertEqual(m.decision(name: "example.com", process: nil, now: Date(timeIntervalSince1970: 100))?.ruleID, "b")
        // Before its deadline the allow does count.
        XCTAssertNil(m.decision(name: "example.com", process: nil, now: Date(timeIntervalSince1970: 5)))
    }

    // MARK: restrictions that cannot be decided from a DNS query

    func testRulesWithPortsTransportProtocolDirectionHelperOrProfileDoNotBlock() throws {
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
        let m = try matcher([ports, tcp, proto, incoming, helper, profile, outgoing])
        for name in ["p.test", "t.test", "n.test", "i.test", "h.test", "pr.test"] { XCTAssertNil(blocked(m, name), name) }
        XCTAssertEqual(blocked(m, "o.test"), "out")
    }
    func testAskAndPresentationRulesDoNotBlock() throws {
        var ask = deny("ask", .domain, "a.test")
        ask.action = .ask
        var hide = deny("hide", .domain, "h.test")
        hide.presentation = .hideFromMonitor
        var bpf = deny("bpf", .domain, "b.test")
        bpf.bpfTarget = true
        XCTAssertTrue(try matcher([ask, hide, bpf]).isEmpty)
    }
    func testProcessScopedRulesApplyToTheQueryingProcessOnly() throws {
        var rule = deny("safari-only", .domain, "social.example")
        rule.process = IdentityPattern(path: Self.safari.path)
        var team = deny("team", .domain, "team.example")
        team.process = IdentityPattern(teamIdentifier: "TEAM123")
        let m = try matcher([rule, team, deny("all", .domain, "all.example")])
        XCTAssertEqual(blocked(m, "social.example", Self.safari), "safari-only")
        XCTAssertNil(blocked(m, "social.example", Self.curl))
        XCTAssertNil(blocked(m, "social.example", nil))
        XCTAssertNil(blocked(m, "team.example", Self.safari))
        var signed = Self.safari
        signed.teamIdentifier = "TEAM123"
        XCTAssertEqual(blocked(m, "team.example", signed), "team")
        // A rule without a process pattern blocks every process, and an unknown one too.
        XCTAssertEqual(blocked(m, "all.example", Self.curl), "all")
        XCTAssertEqual(blocked(m, "all.example", nil), "all")
        // The process-scoped rule loses to nothing: another process falls back to the unscoped rule when both match.
        let both = try matcher([rule, deny("fallback", .domain, "example")])
        XCTAssertEqual(blocked(both, "social.example", Self.curl), "fallback")
    }
    func testUserScopedRule() throws {
        var rule = deny("u", .domain, "u.test")
        rule.userID = 501
        let m = try matcher([rule])
        XCTAssertEqual(m.decision(name: "u.test", process: nil, userID: 501, now: Date())?.ruleID, "u")
        XCTAssertNil(m.decision(name: "u.test", process: nil, userID: 502, now: Date()))
        XCTAssertNil(m.decision(name: "u.test", process: nil, now: Date()))
    }
    func testLifetimes() throws {
        var dated = deny("dated", .domain, "d.test")
        dated.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 100))
        var once = deny("once", .domain, "o.test")
        once.lifetime = Lifetime(.once)
        var quit = deny("quit", .domain, "q.test")
        quit.lifetime = Lifetime(.untilProcessExit, token: "pid-1")
        var restart = deny("restart", .domain, "r.test")
        restart.lifetime = Lifetime(.untilRestart, token: "boot:1")
        let m = try matcher([dated, once, quit, restart])
        XCTAssertEqual(m.decision(name: "d.test", process: nil, now: Date(timeIntervalSince1970: 100))?.ruleID, "dated")
        XCTAssertNil(m.decision(name: "d.test", process: nil, now: Date(timeIntervalSince1970: 101)))
        XCTAssertNil(m.decision(name: "o.test", process: nil, now: Date()))
        XCTAssertEqual(blocked(m, "q.test", Self.safari), "quit")
        XCTAssertNil(blocked(m, "q.test", Self.curl))
        XCTAssertNil(blocked(m, "q.test", nil))
        XCTAssertEqual(m.decision(name: "r.test", process: nil, now: Date(), bootID: "boot:1")?.ruleID, "restart")
        XCTAssertNil(m.decision(name: "r.test", process: nil, now: Date(), bootID: "boot:2"))
        XCTAssertNil(m.decision(name: "r.test", process: nil, now: Date()))
    }
    func testLargeListLookupAndSuffixHelper() throws {
        let rules = (0..<20_000).map { deny("r\($0)", .domain, "d\($0).example") }
        let m = try matcher(rules)
        XCTAssertEqual(m.blockingNameCount, 20_000)
        XCTAssertEqual(blocked(m, "www.d19999.example"), "r19999")
        XCTAssertNil(blocked(m, "d20000.example"))
        XCTAssertEqual(DNSBlockMatcher.suffixes(of: "a.b.com"), ["a.b.com", "b.com", "com"])
        XCTAssertEqual(DNSBlockMatcher.suffixes(of: "a.b.com."), ["a.b.com.", "b.com.", "com."])
    }
}
