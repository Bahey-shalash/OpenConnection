import Foundation
import Testing
@testable import PolicyCore

/// TST-CORE-01: `DNSBlockMatcher` against `PolicyEngine` over the same effective policy. For a query and an outgoing TCP connection to
/// a public address with the queried name verified, the matcher blocks the name exactly when the engine denies the connection, except
/// where the matcher is conservative by design. Each such case names its `Divergence`, and the test asserts that the two disagree there.
extension DNSBlockMatcherTests {
    /// The matcher's answer and the engine's decision for one case.
    private func run(_ testCase: Parity.Case) throws -> (blocked: String?, decision: Decision) {
        let policy = Policy(rules: testCase.rules, groups: testCase.groups, mode: testCase.mode, filterEnabled: testCase.filterEnabled)
        let effective = try Configuration(policy: policy, profiles: testCase.profiles).policy(forProfile: testCase.activeProfile)
        let blocked = try DNSBlockMatcher(policy: effective).decision(
            name: testCase.name, process: testCase.process, userID: 501, now: Parity.now, loginSessionID: "session")?.ruleID
        var engine = try PolicyEngine(policy: effective)
        var flow = Flow(
            id: "f", process: testCase.process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: Parity.address, remotePort: 443,
            verifiedHostnames: [testCase.name], profileID: testCase.activeProfile, timestamp: Parity.now)
        flow.loginSessionID = "session"
        return (blocked, engine.evaluate(flow))
    }

    /// Pins TST-CORE-01, invariants.md F21, F23, F24, N10, N11, N12 and K12: the table of matcher and engine results, agreeing except
    /// where a named divergence says the matcher is conservative by design.
    @Test("the matcher blocks exactly what the engine denies except where it is conservative by design", arguments: Parity.cases)
    func matcherBlocksExactlyWhatTheEngineDeniesExceptWhereItIsConservativeByDesign(testCase: Parity.Case) throws {
        let (blocked, decision) = try run(testCase)
        #expect(blocked == testCase.blockedBy, "matcher")
        #expect(decision.action == testCase.engine, "engine")
        let engineDenies = decision.action == .deny
        switch testCase.divergence {
        case nil: #expect((blocked != nil) == engineDenies, "agreement")
        case .addressAllowNotConsulted: #expect(blocked != nil && !engineDenies, "the matcher blocks, the engine allows")
        case .some(let divergence):
            #expect(blocked == nil && engineDenies, "\(divergence.rawValue): the engine denies, the name resolves")
        }
    }

    /// Pins TST-CORE-01 and invariants.md K12 over generated policies: a blocked name is always one the engine denies (unless an address
    /// allow decides the connection), and a name the engine denies through a name rule is blocked unless a named divergence applies.
    @Test("over generated policies the matcher never blocks what the engine allows")
    func overGeneratedPoliciesTheMatcherNeverBlocksWhatTheEngineAllows() throws {
        let ff = Parity.firefox
        let denies: [(String, Rule)] = [
            ("ordinary domain deny", Parity.rule("d", .deny, .domain, "example")),
            ("blocklist domain entry", Parity.rule("d", .deny, .domain, "ads.example", group: "list")),
            ("blocklist host entry", Parity.rule("d", .deny, .host, "ads.example", group: "list")),
            ("priority 1 host deny", Parity.rule("d", .deny, .host, "ads.example", priority: 1))
        ]
        let others: [(String, Rule?, Parity.Divergence?)] = [
            ("nothing", nil, nil), ("allow-any", Parity.rule("o", .allow), nil), ("allow-any p1", Parity.rule("o", .allow, priority: 1), nil),
            ("allow-any p1 for Firefox", Parity.rule("o", .allow, priority: 1, process: ff), nil), ("ask-any p1", Parity.rule("o", .ask, priority: 1), nil),
            ("ask host", Parity.rule("o", .ask, .host, "ads.example"), nil),
            ("allow host for Firefox", Parity.rule("o", .allow, .host, "ads.example", process: ff), .allowForTheNameKeepsItResolving),
            ("allow domain p2", Parity.rule("o", .allow, .domain, "example", priority: 2), .allowForTheNameKeepsItResolving),
            ("allow ip p1", Parity.rule("o", .allow, .ip, Parity.address, priority: 1), .addressAllowNotConsulted),
            ("allow local network p1", Parity.rule("o", .allow, .localNetwork, priority: 1), nil),
            ("deny-any", Parity.rule("o", .deny), .denyNeedsFactsTheQueryLacks)
        ]
        var checked = 0
        for (denyLabel, denyRule) in denies {
            for (otherLabel, other, divergence) in others {
                for name in ["ads.example", "x.ads.example", "other.example"] {
                    for process in [ff, Parity.curl] {
                        for mode in [OperationMode.interactive, .silentAllow, .silentDeny] {
                            let label = "\(denyLabel) + \(otherLabel), \(name), \(process.path), \(mode)"
                            let testCase = Parity.Case(
                                label: label, rules: [other, denyRule].compactMap { $0 }, name: name, process: process, mode: mode, engine: .ask)
                            let (blocked, decision) = try run(testCase)
                            let engineDenies = decision.action == .deny
                            if blocked != nil, !engineDenies { #expect(divergence == .addressAllowNotConsulted, "blocked but allowed: \(label)") }
                            if engineDenies, blocked == nil {
                                let modeDecided = decision.selectionStatus == .operationMode
                                #expect(modeDecided || divergence != nil && divergence != .addressAllowNotConsulted, "denied but resolving: \(label)")
                            }
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked == 4 * 11 * 3 * 2 * 3)
    }

    /// Wave 2 finding: when several deny rules block a name, the matcher credits the rule the engine credits, so the DNS log and the
    /// connection log name the same rule. The first four cases credited another rule before (the exact host rule, or the earliest).
    /// One set of deny rules and the process that asks, with the sentence that says which rule must win.
    struct CreditCase: Sendable, CustomTestStringConvertible {
        let label: String
        let rules: [Rule]
        let process: ProcessIdentity
        var testDescription: String { label }
    }

    @Test(
        "several denies credit the rule the engine credits",
        arguments: [
            CreditCase(
                label: "a higher-priority domain deny beats an exact host deny",
                rules: [Parity.deny(.host, id: "host"), Parity.deny(.domain, "ads.example", id: "domain") { $0.priority = 1 }], process: Parity.curl),
            CreditCase(
                label: "a later higher-priority deny beats an earlier one",
                rules: [Parity.deny(.domain, "ads.example", id: "first"), Parity.deny(.domain, "example", id: "second") { $0.priority = 1 }],
                process: Parity.curl),
            CreditCase(
                label: "a priority-1 ordinary deny beats a blocklist host entry",
                rules: [
                    Parity.rule("bl", .deny, .host, "ads.example", group: "list"), Parity.deny(.domain, "example", id: "mine") { $0.priority = 1 }
                ], process: Parity.curl),
            CreditCase(
                label: "a blocklist host entry beats a domain entry",
                rules: [
                    Parity.rule("dom", .deny, .domain, "ads.example", group: "list"), Parity.rule("host", .deny, .host, "ads.example", group: "list")
                ], process: Parity.curl),
            CreditCase(
                label: "the longest blocklist domain wins",
                rules: [
                    Parity.rule("short", .deny, .domain, "example", group: "list"), Parity.rule("long", .deny, .domain, "ads.example", group: "list")
                ], process: Parity.curl),
            CreditCase(
                label: "equal rules credit the first in list order",
                rules: [Parity.deny(.domain, "ads.example", id: "one"), Parity.deny(.domain, "ads.example", id: "two")], process: Parity.curl)
        ])
    func severalDeniesCreditTheRuleTheEngineCredits(test: CreditCase) throws {
        for name in ["ads.example", "x.ads.example"] {
            let (blocked, decision) = try run(Parity.Case(label: test.label, rules: test.rules, name: name, process: test.process, engine: .deny))
            #expect(decision.action == .deny, "\(name)")
            #expect(blocked == decision.ruleID, "the DNS log and the connection log name the same rule: \(name)")
        }
    }

    /// The same over generated pairs of deny rules (ordinary and blocklist, host and domain, two priorities, two process scopes). Where the
    /// engine credits a deny for one program, the matcher, which leaves those out, names the other rule if that one blocks for everyone.
    @Test("generated pairs of denies credit the same rule in the matcher and the engine")
    func generatedPairsOfDeniesCreditTheSameRuleInTheMatcherAndTheEngine() throws {
        let ff = Parity.firefox
        var denies: [Rule] = []
        for (kind, value) in [(DestinationKind.host, "ads.example"), (.domain, "ads.example"), (.domain, "example")] {
            for priority in [0, 1] {
                for scoped in [false, true] {
                    denies.append(
                        Parity.rule("o-\(kind)-\(value)-\(priority)-\(scoped)", .deny, kind, value, priority: priority, process: scoped ? ff : nil))
                }
            }
            denies.append(Parity.rule("b-\(kind)-\(value)", .deny, kind, value, group: "list"))
        }
        var checked = 0
        for first in denies.indices {
            for second in denies.indices where first != second {
                for name in ["ads.example", "x.ads.example"] {
                    for process in [ff, Parity.curl] {
                        let label = "\(denies[first].id) + \(denies[second].id), \(name), \(process.path)"
                        let testCase = Parity.Case(label: label, rules: [denies[first], denies[second]], name: name, process: process, engine: .deny)
                        let (blocked, decision) = try run(testCase)
                        let scoped = [first, second].map { denies[$0] }.filter { $0.process != nil }.map(\.id)
                        #expect(blocked.map(scoped.contains) != true, "\(label)")
                        if decision.action == .deny, blocked != nil, decision.selectionStatus != .ambiguousAttribution {
                            #expect(blocked == decision.ruleID || scoped.contains(decision.ruleID ?? ""), "\(label)")
                            checked += 1
                        }
                    }
                }
            }
        }
        #expect(checked > 500)
    }
}
