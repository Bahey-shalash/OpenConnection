import Foundation
import Testing
@testable import PolicyCore

/// BUG-CORE-02 (K12): the DNS proxy blocks a name only when the engine's own ranking lets the deny win for the querying process.
extension DNSBlockMatcherTests {
    static let rankingFirefox = ProcessIdentity(
        path: "/Applications/Firefox.app/Contents/MacOS/firefox", codeIdentifier: "org.mozilla.firefox",
        signatureTrusted: true, instanceID: "pid-ff")
    static let rankingCurl = ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl", signatureTrusted: true, instanceID: "pid-curl")
    static let rankingBlocklist = RuleGroup(id: "list", isBlocklist: true)

    func rankingRule(
        _ id: String, _ action: Action, _ kind: DestinationKind, _ value: String? = nil, priority: Int? = nil, process: ProcessIdentity? = nil,
        group: String? = nil
    ) -> Rule {
        var rule = Rule(id: id, action: action, destination: value.map { Destination(kind, $0) } ?? Destination(kind))
        rule.priority = priority
        rule.groupID = group
        rule.process = process.map { IdentityPattern(path: $0.path) }
        return rule
    }
    func rankingPolicy(_ rules: [Rule]) -> Policy { Policy(rules: rules, groups: [Self.rankingBlocklist]) }
    func rankingBlocked(_ rules: [Rule], _ name: String, _ process: ProcessIdentity?) throws -> String? {
        try DNSBlockMatcher(policy: rankingPolicy(rules)).decision(name: name, process: process, userID: 501, now: Date())?.ruleID
    }
    /// The engine's verdict for an outgoing connection to `name` at a public address.
    func rankingEngineAction(_ rules: [Rule], _ name: String, _ process: ProcessIdentity) throws -> Action {
        var engine = try PolicyEngine(policy: rankingPolicy(rules))
        return engine.evaluate(
            Flow(
                id: "f", process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9",
                remotePort: 443, verifiedHostnames: [name], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        ).action
    }

    @Test("a higher priority allow-any for the process keeps a blocklisted name resolving")
    func aHigherPriorityAllowAnyForTheProcessKeepsABlocklistedNameResolving() throws {
        // The audit's trace: "allow everything for Firefox" at priority 1 against a blocklist entry.
        let rules = [
            rankingRule("ff", .allow, .any, priority: 1, process: Self.rankingFirefox), rankingRule("ads", .deny, .domain, "ads.example", group: "list")
        ]
        #expect(try rankingEngineAction(rules, "ads.example", Self.rankingFirefox) == .allow)
        #expect(try rankingBlocked(rules, "ads.example", Self.rankingFirefox) == nil)
        #expect(try rankingBlocked(rules, "x.ads.example", Self.rankingFirefox) == nil)
        // Other processes still get the blocked answer, as the engine denies them.
        #expect(try rankingEngineAction(rules, "ads.example", Self.rankingCurl) == .deny)
        #expect(try rankingBlocked(rules, "ads.example", Self.rankingCurl) == "ads")
        // An unknown process might be Firefox, so the name is resolved and the filter decides.
        #expect(try rankingBlocked(rules, "ads.example", nil) == nil)
    }
    @Test("an allow-any at the same priority still loses to the blocklist and to a name deny")
    func anAllowAnyAtTheSamePriorityStillLosesToTheBlocklistAndToANameDeny() throws {
        let rules = [
            rankingRule("ff", .allow, .any, process: Self.rankingFirefox), rankingRule("ads", .deny, .domain, "ads.example", group: "list"),
            rankingRule("own", .deny, .host, "track.example")
        ]
        for name in ["ads.example", "track.example"] { #expect(try rankingEngineAction(rules, name, Self.rankingFirefox) == .deny, "\(name)") }
        #expect(try rankingBlocked(rules, "ads.example", Self.rankingFirefox) == "ads")
        #expect(try rankingBlocked(rules, "track.example", Self.rankingFirefox) == "own")
    }
    @Test("a higher priority allow-any keeps an ordinary deny resolving unless the deny ranks higher")
    func aHigherPriorityAllowAnyKeepsAnOrdinaryDenyResolvingUnlessTheDenyRanksHigher() throws {
        let rules = [
            rankingRule("ff", .allow, .any, priority: 1, process: Self.rankingFirefox), rankingRule("low", .deny, .domain, "low.example"),
            rankingRule("high", .deny, .domain, "high.example", priority: 2)
        ]
        #expect(try rankingEngineAction(rules, "low.example", Self.rankingFirefox) == .allow)
        #expect(try rankingBlocked(rules, "low.example", Self.rankingFirefox) == nil)
        #expect(try rankingEngineAction(rules, "high.example", Self.rankingFirefox) == .deny)
        #expect(try rankingBlocked(rules, "high.example", Self.rankingFirefox) == "high")
    }
    @Test("an outranked deny falls back to another deny that still wins")
    func anOutrankedDenyFallsBackToAnotherDenyThatStillWins() throws {
        // The exact host deny loses to the priority 1 allow; the priority 2 domain deny beats it, so the name stays blocked.
        let rules = [
            rankingRule("ff", .allow, .any, priority: 1), rankingRule("host", .deny, .host, "a.example"),
            rankingRule("domain", .deny, .domain, "example", priority: 2)
        ]
        #expect(try rankingEngineAction(rules, "a.example", Self.rankingCurl) == .deny)
        #expect(try rankingBlocked(rules, "a.example", Self.rankingCurl) == "domain")
    }
    @Test("a higher ranked ask rule keeps the name resolving")
    func aHigherRankedAskRuleKeepsTheNameResolving() throws {
        // An ask for the exact host outranks a domain deny; an ask with an any destination outranks it only with a higher priority.
        let host = [rankingRule("ask", .ask, .host, "a.example"), rankingRule("deny", .deny, .domain, "example")]
        #expect(try rankingEngineAction(host, "a.example", Self.rankingCurl) != .deny)
        #expect(try rankingBlocked(host, "a.example", Self.rankingCurl) == nil)
        #expect(try rankingBlocked(host, "b.example", Self.rankingCurl) == "deny")
        let any = [rankingRule("ask", .ask, .any, priority: 1), rankingRule("deny", .deny, .domain, "example")]
        #expect(try rankingBlocked(any, "a.example", Self.rankingCurl) == nil)
        let samePriority = [rankingRule("ask", .ask, .any), rankingRule("deny", .deny, .domain, "example")]
        #expect(try rankingBlocked(samePriority, "a.example", Self.rankingCurl) == "deny")
    }
    @Test("an outranking rule that cannot apply to the query does not unblock")
    func anOutrankingRuleThatCannotApplyToTheQueryDoesNotUnblock() throws {
        var otherUser = rankingRule("u", .allow, .any, priority: 1)
        otherUser.userID = 502
        var expired = rankingRule("old", .allow, .any, priority: 1)
        expired.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 10))
        var incoming = rankingRule("in", .allow, .any, priority: 1)
        incoming.direction = .incoming
        var disabled = rankingRule("off", .allow, .any, priority: 1)
        disabled.enabled = false
        let rules = [otherUser, expired, incoming, disabled, rankingRule("ads", .deny, .domain, "ads.example", group: "list")]
        let matcher = try DNSBlockMatcher(policy: rankingPolicy(rules))
        #expect(matcher.decision(name: "ads.example", process: Self.rankingCurl, userID: 501, now: Date(timeIntervalSince1970: 100))?.ruleID == "ads")
        // Ports and transport are not in a DNS query, so an outranking allow restricted by them still keeps the name resolving.
        var ports = rankingRule("ports", .allow, .any, priority: 1)
        ports.ports = [PortRange(443)]
        ports.transport = .tcp
        #expect(try rankingBlocked([ports, rankingRule("ads", .deny, .domain, "ads.example", group: "list")], "ads.example", Self.rankingCurl) == nil)
    }
    /// TST-CORE-01 in small: over generated pairs of an allow or ask with an any destination and a deny for the name, the matcher blocks
    /// exactly when the engine denies the connection.
    @Test("over generated rule pairs the matcher blocks exactly when the engine denies")
    func overGeneratedRulePairsTheMatcherBlocksExactlyWhenTheEngineDenies() throws {
        var checked = 0
        for overrideAction in [Action.allow, .ask] {
            for overridePriority in [0, 1, 3] {
                for scoped in [false, true] {
                    for (denyKind, denyPriority, group) in [
                        (DestinationKind.domain, 0, "list"), (.host, 0, "list"), (.domain, 0, nil), (.host, 0, nil),
                        (.domain, 1, nil), (.host, 2, nil), (.domain, 3, nil)
                    ] as [(DestinationKind, Int, String?)] {
                        let rules = [
                            rankingRule("o", overrideAction, .any, priority: overridePriority, process: scoped ? Self.rankingFirefox : nil),
                            rankingRule("d", .deny, denyKind, "ads.example", priority: denyPriority == 0 ? nil : denyPriority, group: group)
                        ]
                        for process in [Self.rankingFirefox, Self.rankingCurl] {
                            let label =
                                "\(overrideAction) p\(overridePriority) scoped \(scoped) vs \(denyKind) p\(denyPriority) \(group ?? "ordinary") "
                                + (process.path ?? "")
                            let engineDenies = try rankingEngineAction(rules, "ads.example", process) == .deny
                            #expect(try (rankingBlocked(rules, "ads.example", process) != nil) == engineDenies, "\(label)")
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked == 168)
    }
}
