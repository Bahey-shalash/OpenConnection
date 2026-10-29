import Foundation
import XCTest
@testable import PolicyCore

/// BUG-CORE-02 (K12): the DNS proxy blocks a name only when the engine's own ranking lets the deny win for the querying process.
final class DNSBlockFollowsRuleRankingTests: XCTestCase {
    static let firefox = ProcessIdentity(
        path: "/Applications/Firefox.app/Contents/MacOS/firefox", codeIdentifier: "org.mozilla.firefox",
        signatureTrusted: true, instanceID: "pid-ff")
    static let curl = ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl", signatureTrusted: true, instanceID: "pid-curl")
    static let blocklist = RuleGroup(id: "list", isBlocklist: true)

    func rule(
        _ id: String, _ action: Action, _ kind: DestinationKind, _ value: String? = nil, priority: Int? = nil, process: ProcessIdentity? = nil,
        group: String? = nil
    ) -> Rule {
        var rule = Rule(id: id, action: action, destination: value.map { Destination(kind, $0) } ?? Destination(kind))
        rule.priority = priority
        rule.groupID = group
        rule.process = process.map { IdentityPattern(path: $0.path) }
        return rule
    }
    func policy(_ rules: [Rule]) -> Policy { Policy(rules: rules, groups: [Self.blocklist]) }
    func blocked(_ rules: [Rule], _ name: String, _ process: ProcessIdentity?) throws -> String? {
        try DNSBlockMatcher(policy: policy(rules)).decision(name: name, process: process, userID: 501, now: Date())?.ruleID
    }
    /// The engine's verdict for an outgoing connection to `name` at a public address.
    func engineAction(_ rules: [Rule], _ name: String, _ process: ProcessIdentity) throws -> Action {
        var engine = try PolicyEngine(policy: policy(rules))
        return engine.evaluate(
            Flow(
                id: "f", process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9",
                remotePort: 443, verifiedHostnames: [name], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        ).action
    }

    func testHigherPriorityAllowAnyForTheProcessKeepsABlocklistedNameResolving() throws {
        // The audit's trace: "allow everything for Firefox" at priority 1 against a blocklist entry.
        let rules = [rule("ff", .allow, .any, priority: 1, process: Self.firefox), rule("ads", .deny, .domain, "ads.example", group: "list")]
        XCTAssertEqual(try engineAction(rules, "ads.example", Self.firefox), .allow)
        XCTAssertNil(try blocked(rules, "ads.example", Self.firefox))
        XCTAssertNil(try blocked(rules, "x.ads.example", Self.firefox))
        // Other processes still get the blocked answer, as the engine denies them.
        XCTAssertEqual(try engineAction(rules, "ads.example", Self.curl), .deny)
        XCTAssertEqual(try blocked(rules, "ads.example", Self.curl), "ads")
        // An unknown process might be Firefox, so the name is resolved and the filter decides.
        XCTAssertNil(try blocked(rules, "ads.example", nil))
    }
    func testAllowAnyAtTheSamePriorityStillLosesToTheBlocklistAndToANameDeny() throws {
        let rules = [
            rule("ff", .allow, .any, process: Self.firefox), rule("ads", .deny, .domain, "ads.example", group: "list"),
            rule("own", .deny, .host, "track.example")
        ]
        for name in ["ads.example", "track.example"] { XCTAssertEqual(try engineAction(rules, name, Self.firefox), .deny, name) }
        XCTAssertEqual(try blocked(rules, "ads.example", Self.firefox), "ads")
        XCTAssertEqual(try blocked(rules, "track.example", Self.firefox), "own")
    }
    func testHigherPriorityAllowAnyKeepsAnOrdinaryDenyResolvingUnlessTheDenyRanksHigher() throws {
        let rules = [
            rule("ff", .allow, .any, priority: 1, process: Self.firefox), rule("low", .deny, .domain, "low.example"),
            rule("high", .deny, .domain, "high.example", priority: 2)
        ]
        XCTAssertEqual(try engineAction(rules, "low.example", Self.firefox), .allow)
        XCTAssertNil(try blocked(rules, "low.example", Self.firefox))
        XCTAssertEqual(try engineAction(rules, "high.example", Self.firefox), .deny)
        XCTAssertEqual(try blocked(rules, "high.example", Self.firefox), "high")
    }
    func testAnOutrankedDenyFallsBackToAnotherDenyThatStillWins() throws {
        // The exact host deny loses to the priority 1 allow; the priority 2 domain deny beats it, so the name stays blocked.
        let rules = [rule("ff", .allow, .any, priority: 1), rule("host", .deny, .host, "a.example"), rule("domain", .deny, .domain, "example", priority: 2)]
        XCTAssertEqual(try engineAction(rules, "a.example", Self.curl), .deny)
        XCTAssertEqual(try blocked(rules, "a.example", Self.curl), "domain")
    }
    func testAHigherRankedAskRuleKeepsTheNameResolving() throws {
        // An ask for the exact host outranks a domain deny; an ask with an any destination outranks it only with a higher priority.
        let host = [rule("ask", .ask, .host, "a.example"), rule("deny", .deny, .domain, "example")]
        XCTAssertNotEqual(try engineAction(host, "a.example", Self.curl), .deny)
        XCTAssertNil(try blocked(host, "a.example", Self.curl))
        XCTAssertEqual(try blocked(host, "b.example", Self.curl), "deny")
        let any = [rule("ask", .ask, .any, priority: 1), rule("deny", .deny, .domain, "example")]
        XCTAssertNil(try blocked(any, "a.example", Self.curl))
        let samePriority = [rule("ask", .ask, .any), rule("deny", .deny, .domain, "example")]
        XCTAssertEqual(try blocked(samePriority, "a.example", Self.curl), "deny")
    }
    func testAnOutrankingRuleThatCannotApplyToTheQueryDoesNotUnblock() throws {
        var otherUser = rule("u", .allow, .any, priority: 1)
        otherUser.userID = 502
        var expired = rule("old", .allow, .any, priority: 1)
        expired.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 10))
        var incoming = rule("in", .allow, .any, priority: 1)
        incoming.direction = .incoming
        var disabled = rule("off", .allow, .any, priority: 1)
        disabled.enabled = false
        let rules = [otherUser, expired, incoming, disabled, rule("ads", .deny, .domain, "ads.example", group: "list")]
        let matcher = try DNSBlockMatcher(policy: policy(rules))
        XCTAssertEqual(matcher.decision(name: "ads.example", process: Self.curl, userID: 501, now: Date(timeIntervalSince1970: 100))?.ruleID, "ads")
        // Ports and transport are not in a DNS query, so an outranking allow restricted by them still keeps the name resolving.
        var ports = rule("ports", .allow, .any, priority: 1)
        ports.ports = [PortRange(443)]
        ports.transport = .tcp
        XCTAssertNil(try blocked([ports, rule("ads", .deny, .domain, "ads.example", group: "list")], "ads.example", Self.curl))
    }
    /// TST-CORE-01 in small: over generated pairs of an allow or ask with an any destination and a deny for the name, the matcher blocks
    /// exactly when the engine denies the connection.
    func testMatcherBlocksExactlyWhenTheEngineDeniesOverGeneratedRulePairs() throws {
        var checked = 0
        for overrideAction in [Action.allow, .ask] {
            for overridePriority in [0, 1, 3] {
                for scoped in [false, true] {
                    for (denyKind, denyPriority, group) in [
                        (DestinationKind.domain, 0, "list"), (.host, 0, "list"), (.domain, 0, nil), (.host, 0, nil),
                        (.domain, 1, nil), (.host, 2, nil), (.domain, 3, nil)
                    ] as [(DestinationKind, Int, String?)] {
                        let rules = [
                            rule("o", overrideAction, .any, priority: overridePriority, process: scoped ? Self.firefox : nil),
                            rule("d", .deny, denyKind, "ads.example", priority: denyPriority == 0 ? nil : denyPriority, group: group)
                        ]
                        for process in [Self.firefox, Self.curl] {
                            let label =
                                "\(overrideAction) p\(overridePriority) scoped \(scoped) vs \(denyKind) p\(denyPriority) \(group ?? "ordinary") "
                                + (process.path ?? "")
                            let engineDenies = try engineAction(rules, "ads.example", process) == .deny
                            XCTAssertEqual(try blocked(rules, "ads.example", process) != nil, engineDenies, label)
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(checked, 168)
    }
}
