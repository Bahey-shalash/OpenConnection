import Foundation
import XCTest
@testable import PolicyCore

/// TST-CORE-01: `DNSBlockMatcher` against `PolicyEngine` over the same effective policy. For a query and an outgoing TCP connection to
/// a public address with the queried name verified, the matcher blocks the name exactly when the engine denies the connection, except
/// where the matcher is conservative by design. Each such case names its `Divergence`, and the test asserts that the two disagree there.
final class DNSBlockMatcherParityTests: XCTestCase {
    /// Where the matcher and the engine disagree today on purpose (`DNSBlockMatcher`'s type comment, invariants.md N10 and N11).
    enum Divergence: String {
        /// N11: any enabled allow for the name keeps it resolving, whatever process, ports or priority it has; the filter decides per
        /// connection, so the engine may still deny. The matcher resolves where the engine denies.
        case allowForTheNameKeepsItResolving
        /// N10: a deny that names facts a DNS query does not carry (ports, transport, protocol, helper, profile, incoming) or that has no
        /// host or domain destination never blocks a name. The matcher resolves where the engine denies.
        case denyNeedsFactsTheQueryLacks
        /// N10: a Once rule never blocks a name (a query cannot consume it). The matcher resolves where the engine denies.
        case onceNeverBlocks
        /// N10: the operation mode is not consulted, so Silent Deny (or an Ask winner under it) blocks no name.
        case operationModeNotConsulted
        /// N11: allows with an address destination are not consulted, because the query does not carry the answer's address. This is the
        /// one case where the matcher blocks a name the engine allows (here the connection goes to the allowed address).
        case addressAllowNotConsulted
    }

    struct Case {
        var label: String
        var rules: [Rule]
        var name = "ads.example"
        var process = DNSBlockMatcherParityTests.curl
        var mode = OperationMode.interactive
        var filterEnabled: Bool? = nil
        var groups: [RuleGroup] = [DNSBlockMatcherParityTests.blocklist, DNSBlockMatcherParityTests.mine]
        var profiles: [Profile] = [Profile(id: "home", name: "Home"), Profile(id: "work", name: "Work")]
        var activeProfile: String? = nil
        /// The rule the matcher answers with, nil when the name resolves.
        var blockedBy: String?
        var engine: Action
        var divergence: Divergence? = nil
    }

    static let firefox = ProcessIdentity(path: "/Applications/Firefox.app/Contents/MacOS/firefox", signatureTrusted: true, instanceID: "pid-ff")
    static let curl = ProcessIdentity(path: "/usr/bin/curl", signatureTrusted: true, instanceID: "pid-curl")
    static let blocklist = RuleGroup(id: "list", isBlocklist: true)
    static let mine: RuleGroup = {
        var group = RuleGroup(id: "mine")
        group.disabledInProfiles = ["work"]
        return group
    }()
    static let now = Date(timeIntervalSince1970: 1_000_000)
    static let address = "203.0.113.9"

    static func rule(
        _ id: String, _ action: Action, _ kind: DestinationKind = .any, _ value: String? = nil, priority: Int? = nil, group: String? = nil,
        process: ProcessIdentity? = nil, configure: (inout Rule) -> Void = { _ in }
    ) -> Rule {
        var rule = Rule(id: id, action: action, destination: Destination(kind, value))
        rule.priority = priority
        rule.groupID = group
        rule.process = process.map { IdentityPattern(path: $0.path) }
        configure(&rule)
        return rule
    }
    private static func deny(_ kind: DestinationKind = .domain, _ value: String = "ads.example", id: String = "d", configure: (inout Rule) -> Void = { _ in })
        -> Rule
    {
        rule(id, .deny, kind, value, configure: configure)
    }

    /// The matcher's answer and the engine's decision for one case.
    private func run(_ testCase: Case) throws -> (blocked: String?, decision: Decision) {
        let policy = Policy(rules: testCase.rules, groups: testCase.groups, mode: testCase.mode, filterEnabled: testCase.filterEnabled)
        let effective = try Configuration(policy: policy, profiles: testCase.profiles).policy(forProfile: testCase.activeProfile)
        let blocked = try DNSBlockMatcher(policy: effective).decision(
            name: testCase.name, process: testCase.process, userID: 501, now: Self.now, loginSessionID: "session")?.ruleID
        var engine = try PolicyEngine(policy: effective)
        var flow = Flow(
            id: "f", process: testCase.process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: Self.address, remotePort: 443,
            verifiedHostnames: [testCase.name], profileID: testCase.activeProfile, timestamp: Self.now)
        flow.loginSessionID = "session"
        return (blocked, engine.evaluate(flow))
    }

    static let cases: [Case] = {
        let ff = firefox
        return [
            // Name matching: a domain covers itself and every name below it on a label boundary; a host only itself.
            Case(label: "domain deny, exact name", rules: [deny()], blockedBy: "d", engine: .deny),
            Case(label: "domain deny, subdomain", rules: [deny()], name: "x.y.ads.example", blockedBy: "d", engine: .deny),
            Case(label: "domain deny, no label boundary", rules: [deny()], name: "notads.example", blockedBy: nil, engine: .ask),
            Case(label: "host deny, exact name", rules: [deny(.host)], blockedBy: "d", engine: .deny),
            Case(label: "host deny, subdomain", rules: [deny(.host)], name: "x.ads.example", blockedBy: nil, engine: .ask),
            Case(
                label: "IDN domain deny, ACE query", rules: [deny(.domain, "b\u{FC}cher.example")], name: "xn--bcher-kva.example", blockedBy: "d", engine: .deny
            ),
            // Blocklist entries and the recovered gateway.
            Case(label: "blocklist entry", rules: [rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl", engine: .deny),
            Case(
                label: "blocklist entry beats an allow-any at priority 0", rules: [rule("a", .allow), rule("bl", .deny, .domain, "ads.example", group: "list")],
                blockedBy: "bl", engine: .deny),
            Case(
                label: "allow-any at priority 1 beats a blocklist entry",
                rules: [rule("a", .allow, priority: 1), rule("bl", .deny, .domain, "ads.example", group: "list")],
                blockedBy: nil, engine: .allow),
            Case(
                label: "allow-any for another process does not save the entry",
                rules: [rule("a", .allow, priority: 1, process: ff), rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl", engine: .deny),
            Case(
                label: "allow-any for the querying process saves the entry",
                rules: [rule("a", .allow, priority: 1, process: ff), rule("bl", .deny, .domain, "ads.example", group: "list")], process: ff, blockedBy: nil,
                engine: .allow),
            Case(
                label: "disabled blocklist entry",
                rules: [rule("bl", .deny, .domain, "ads.example", group: "list")],
                groups: [RuleGroup(id: "list", isBlocklist: true, disabledDomains: ["ads.example"]), mine], blockedBy: nil, engine: .ask),
            Case(
                label: "an IP allow at priority 0 keeps the ordinary verdict against a blocklist entry",
                rules: [rule("ip", .allow, .ip, address), rule("bl", .deny, .domain, "ads.example", group: "list")], blockedBy: "bl", engine: .allow,
                divergence: .addressAllowNotConsulted),
            // Priority and `outranksForCertain` between ordinary rules.
            Case(label: "higher-priority allow-any beats a name deny", rules: [rule("a", .allow, priority: 1), deny()], blockedBy: nil, engine: .allow),
            Case(
                label: "higher-priority name deny beats an allow-any", rules: [rule("a", .allow, priority: 1), deny { $0.priority = 2 }], blockedBy: "d",
                engine: .deny),
            Case(label: "allow-any at the same priority loses to a name deny", rules: [rule("a", .allow), deny()], blockedBy: "d", engine: .deny),
            Case(label: "higher-priority ask-any keeps the name resolving", rules: [rule("q", .ask, priority: 1), deny()], blockedBy: nil, engine: .ask),
            Case(
                label: "an ask for the exact host outranks a domain deny", rules: [rule("q", .ask, .host, "ads.example"), deny()], blockedBy: nil,
                engine: .ask),
            Case(
                label: "an exact host allow for the process outranks a domain deny", rules: [rule("h", .allow, .host, "ads.example"), deny()], blockedBy: nil,
                engine: .allow),
            Case(
                label: "a domain allow for the name keeps a host deny resolving although the host deny wins",
                rules: [rule("a", .allow, .domain, "ads.example"), deny(.host)], blockedBy: nil, engine: .deny, divergence: .allowForTheNameKeepsItResolving),
            Case(
                label: "a host allow for another process keeps the name resolving",
                rules: [rule("h", .allow, .host, "ads.example", process: ff), deny()], blockedBy: nil, engine: .deny,
                divergence: .allowForTheNameKeepsItResolving),
            Case(
                label: "a lower-priority host allow keeps the name resolving", rules: [rule("h", .allow, .host, "ads.example"), deny { $0.priority = 1 }],
                blockedBy: nil, engine: .deny, divergence: .allowForTheNameKeepsItResolving),
            Case(
                label: "an expired host allow does not",
                rules: [rule("h", .allow, .host, "ads.example") { $0.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1)) }, deny()],
                blockedBy: "d", engine: .deny),
            Case(
                label: "a higher-priority IP allow for the connection's address", rules: [rule("ip", .allow, .ip, address, priority: 1), deny()],
                blockedBy: "d",
                engine: .allow, divergence: .addressAllowNotConsulted),
            Case(
                label: "a higher-priority name deny beats that IP allow", rules: [rule("ip", .allow, .ip, address), deny { $0.priority = 1 }], blockedBy: "d",
                engine: .deny),
            // Disabled rules and groups, the filter switch and the operation mode.
            Case(label: "disabled rule", rules: [deny { $0.enabled = false }], blockedBy: nil, engine: .ask),
            Case(label: "disabled group", rules: [deny { $0.groupID = "off" }], groups: [RuleGroup(id: "off", enabled: false)], blockedBy: nil, engine: .ask),
            Case(label: "filter off", rules: [deny()], filterEnabled: false, blockedBy: nil, engine: .allow),
            Case(label: "Silent Allow still blocks a deny", rules: [deny()], mode: .silentAllow, blockedBy: "d", engine: .deny),
            Case(label: "Silent Deny with no rule", rules: [], mode: .silentDeny, blockedBy: nil, engine: .deny, divergence: .operationModeNotConsulted),
            Case(
                label: "an Ask winner under Silent Deny", rules: [rule("q", .ask, priority: 1), deny()], mode: .silentDeny, blockedBy: nil, engine: .deny,
                divergence: .operationModeNotConsulted),
            // Scope that a query carries (process, user, lifetime) and scope it does not.
            Case(label: "process-scoped deny, other process", rules: [deny { $0.process = IdentityPattern(path: ff.path) }], blockedBy: nil, engine: .ask),
            Case(
                label: "process-scoped deny, that process", rules: [deny { $0.process = IdentityPattern(path: ff.path) }], process: ff, blockedBy: "d",
                engine: .deny),
            Case(label: "deny for another user", rules: [deny { $0.userID = 502 }], blockedBy: nil, engine: .ask),
            Case(label: "deny for this user", rules: [deny { $0.userID = 501 }], blockedBy: "d", engine: .deny),
            Case(label: "outgoing deny", rules: [deny { $0.direction = .outgoing }], blockedBy: "d", engine: .deny),
            Case(label: "incoming deny", rules: [deny { $0.direction = .incoming }], blockedBy: nil, engine: .ask),
            Case(
                label: "until-logout deny of this session", rules: [deny { $0.lifetime = Lifetime(.untilLogout, token: "session") }], blockedBy: "d",
                engine: .deny),
            Case(
                label: "until-logout deny of another session", rules: [deny { $0.lifetime = Lifetime(.untilLogout, token: "old") }], blockedBy: nil,
                engine: .ask),
            Case(
                label: "expired dated deny", rules: [deny { $0.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1)) }], blockedBy: nil,
                engine: .ask),
            Case(label: "once deny", rules: [deny { $0.lifetime = Lifetime(.once) }], blockedBy: nil, engine: .deny, divergence: .onceNeverBlocks),
            Case(
                label: "deny on port 443", rules: [deny { $0.ports = [PortRange(443)] }], blockedBy: nil, engine: .deny,
                divergence: .denyNeedsFactsTheQueryLacks),
            Case(label: "TCP deny", rules: [deny { $0.transport = .tcp }], blockedBy: nil, engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
            Case(label: "deny of any destination", rules: [rule("any", .deny)], blockedBy: nil, engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
            // Profiles: the effective policy of the active profile.
            Case(label: "group on in profile Home", rules: [deny { $0.groupID = "mine" }], activeProfile: "home", blockedBy: "d", engine: .deny),
            Case(label: "group off in profile Work", rules: [deny { $0.groupID = "mine" }], activeProfile: "work", blockedBy: nil, engine: .ask),
            Case(label: "group with no profile active", rules: [deny { $0.groupID = "mine" }], blockedBy: "d", engine: .deny),
            Case(
                label: "deny for profile Work while Work is active", rules: [deny { $0.profileID = "work" }], activeProfile: "work", blockedBy: nil,
                engine: .deny, divergence: .denyNeedsFactsTheQueryLacks),
            Case(
                label: "deny for profile Work while Home is active", rules: [deny { $0.profileID = "work" }], activeProfile: "home", blockedBy: nil,
                engine: .ask),
            Case(
                label: "Silent Allow profile, deny still blocks", rules: [deny()], profiles: [Profile(id: "home", name: "Home", mode: .silentAllow)],
                activeProfile: "home", blockedBy: "d", engine: .deny)
        ]
    }()

    /// Pins TST-CORE-01, invariants.md F21, F23, F24, N10, N11, N12 and K12: the table of matcher and engine results, agreeing except
    /// where a named divergence says the matcher is conservative by design.
    func testMatcherAndEngineOverTheTable() throws {
        for testCase in Self.cases {
            let (blocked, decision) = try run(testCase)
            XCTAssertEqual(blocked, testCase.blockedBy, "matcher: \(testCase.label)")
            XCTAssertEqual(decision.action, testCase.engine, "engine: \(testCase.label)")
            let engineDenies = decision.action == .deny
            switch testCase.divergence {
            case nil: XCTAssertEqual(blocked != nil, engineDenies, "agreement: \(testCase.label)")
            case .addressAllowNotConsulted: XCTAssertTrue(blocked != nil && !engineDenies, "the matcher blocks, the engine allows: \(testCase.label)")
            case .some(let divergence):
                XCTAssertTrue(blocked == nil && engineDenies, "\(divergence.rawValue): the engine denies, the name resolves: \(testCase.label)")
            }
        }
    }

    /// Pins TST-CORE-01 and invariants.md K12 over generated policies: a blocked name is always one the engine denies (unless an address
    /// allow decides the connection), and a name the engine denies through a name rule is blocked unless a named divergence applies.
    func testGeneratedPoliciesNeverBlockWhatTheEngineAllows() throws {
        let ff = Self.firefox
        let denies: [(String, Rule)] = [
            ("ordinary domain deny", Self.rule("d", .deny, .domain, "example")),
            ("blocklist domain entry", Self.rule("d", .deny, .domain, "ads.example", group: "list")),
            ("blocklist host entry", Self.rule("d", .deny, .host, "ads.example", group: "list")),
            ("priority 1 host deny", Self.rule("d", .deny, .host, "ads.example", priority: 1))
        ]
        let others: [(String, Rule?, Divergence?)] = [
            ("nothing", nil, nil), ("allow-any", Self.rule("o", .allow), nil), ("allow-any p1", Self.rule("o", .allow, priority: 1), nil),
            ("allow-any p1 for Firefox", Self.rule("o", .allow, priority: 1, process: ff), nil), ("ask-any p1", Self.rule("o", .ask, priority: 1), nil),
            ("ask host", Self.rule("o", .ask, .host, "ads.example"), nil),
            ("allow host for Firefox", Self.rule("o", .allow, .host, "ads.example", process: ff), .allowForTheNameKeepsItResolving),
            ("allow domain p2", Self.rule("o", .allow, .domain, "example", priority: 2), .allowForTheNameKeepsItResolving),
            ("allow ip p1", Self.rule("o", .allow, .ip, Self.address, priority: 1), .addressAllowNotConsulted),
            ("allow local network p1", Self.rule("o", .allow, .localNetwork, priority: 1), nil),
            ("deny-any", Self.rule("o", .deny), .denyNeedsFactsTheQueryLacks)
        ]
        var checked = 0
        for (denyLabel, denyRule) in denies {
            for (otherLabel, other, divergence) in others {
                for name in ["ads.example", "x.ads.example", "other.example"] {
                    for process in [ff, Self.curl] {
                        for mode in [OperationMode.interactive, .silentAllow, .silentDeny] {
                            let label = "\(denyLabel) + \(otherLabel), \(name), \(process.path), \(mode)"
                            let testCase = Case(
                                label: label, rules: [other, denyRule].compactMap { $0 }, name: name, process: process, mode: mode, engine: .ask)
                            let (blocked, decision) = try run(testCase)
                            let engineDenies = decision.action == .deny
                            if blocked != nil, !engineDenies { XCTAssertEqual(divergence, .addressAllowNotConsulted, "blocked but allowed: \(label)") }
                            if engineDenies, blocked == nil {
                                let modeDecided = decision.selectionStatus == .operationMode
                                XCTAssertTrue(modeDecided || divergence != nil && divergence != .addressAllowNotConsulted, "denied but resolving: \(label)")
                            }
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertEqual(checked, 4 * 11 * 3 * 2 * 3)
    }

    /// Wave 2 finding: when several deny rules block a name, the matcher credits the rule the engine credits, so the DNS log and the
    /// connection log name the same rule. The first four cases credited another rule before (the exact host rule, or the earliest).
    func testSeveralDeniesCreditTheRuleTheEngineCredits() throws {
        let ff = Self.firefox
        let cases: [(String, [Rule], ProcessIdentity)] = [
            (
                "a higher-priority domain deny beats an exact host deny",
                [Self.deny(.host, id: "host"), Self.deny(.domain, "ads.example", id: "domain") { $0.priority = 1 }], Self.curl
            ),
            (
                "a later higher-priority deny beats an earlier one",
                [Self.deny(.domain, "ads.example", id: "first"), Self.deny(.domain, "example", id: "second") { $0.priority = 1 }], Self.curl
            ),
            (
                "a process-scoped deny beats an unscoped one of the same priority",
                [Self.deny(.domain, "example", id: "any"), Self.deny(.domain, "ads.example", id: "scoped") { $0.process = IdentityPattern(path: ff.path) }],
                ff
            ),
            (
                "a priority-1 ordinary deny beats a blocklist host entry",
                [Self.rule("bl", .deny, .host, "ads.example", group: "list"), Self.deny(.domain, "example", id: "mine") { $0.priority = 1 }], Self.curl
            ),
            (
                "a blocklist host entry beats a domain entry",
                [
                    Self.rule("dom", .deny, .domain, "ads.example", group: "list"), Self.rule("host", .deny, .host, "ads.example", group: "list")
                ], Self.curl
            ),
            (
                "the longest blocklist domain wins",
                [Self.rule("short", .deny, .domain, "example", group: "list"), Self.rule("long", .deny, .domain, "ads.example", group: "list")], Self.curl
            ),
            (
                "equal rules credit the first in list order",
                [Self.deny(.domain, "ads.example", id: "one"), Self.deny(.domain, "ads.example", id: "two")], Self.curl
            )
        ]
        for (label, rules, process) in cases {
            for name in ["ads.example", "x.ads.example"] {
                let (blocked, decision) = try run(Case(label: label, rules: rules, name: name, process: process, engine: .deny))
                XCTAssertEqual(decision.action, .deny, "\(label), \(name)")
                XCTAssertEqual(blocked, decision.ruleID, "the DNS log and the connection log name the same rule: \(label), \(name)")
            }
        }
    }

    /// The same over generated pairs of deny rules (ordinary and blocklist, host and domain, two priorities, two process scopes).
    func testGeneratedDenyPairsCreditTheSameRule() throws {
        let ff = Self.firefox
        var denies: [Rule] = []
        for (kind, value) in [(DestinationKind.host, "ads.example"), (.domain, "ads.example"), (.domain, "example")] {
            for priority in [0, 1] {
                for scoped in [false, true] {
                    denies.append(
                        Self.rule("o-\(kind)-\(value)-\(priority)-\(scoped)", .deny, kind, value, priority: priority, process: scoped ? ff : nil))
                }
            }
            denies.append(Self.rule("b-\(kind)-\(value)", .deny, kind, value, group: "list"))
        }
        var checked = 0
        for first in denies.indices {
            for second in denies.indices where first != second {
                for name in ["ads.example", "x.ads.example"] {
                    for process in [ff, Self.curl] {
                        let label = "\(denies[first].id) + \(denies[second].id), \(name), \(process.path)"
                        let testCase = Case(label: label, rules: [denies[first], denies[second]], name: name, process: process, engine: .deny)
                        let (blocked, decision) = try run(testCase)
                        if decision.action == .deny, blocked != nil, decision.selectionStatus != .ambiguousAttribution {
                            XCTAssertEqual(blocked, decision.ruleID, label)
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 500)
    }
}
