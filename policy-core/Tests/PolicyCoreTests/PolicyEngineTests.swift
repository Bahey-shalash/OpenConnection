import Foundation
import Testing
@testable import PolicyCore

struct PolicyEngineTests {
    func flow(_ ip: String = "203.0.113.5", host: String = "api.example.com", id: String = "f1") -> Flow {
        Flow(
            id: id,
            process: ProcessIdentity(
                path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "org.example.app", signatureTrusted: true, instanceID: "pid-start"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: ip, remotePort: 443, verifiedHostnames: [host],
            timestamp: Date(timeIntervalSince1970: 100))
    }
    @Test("the no-rule-matched flag marks only decisions the operation mode made")
    func theNoRuleMatchedFlagMarksOnlyDecisionsTheOperationModeMade() throws {
        // No rule: the operation mode decides in every mode, and the decision says so.
        for mode in [OperationMode.interactive, .silentAllow, .silentDeny] {
            var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "other", action: .deny, destination: Destination(.ip, "198.51.100.1"))], mode: mode))
            #expect(engine.evaluate(flow()).noRuleMatched == true, "\(mode)")
        }
        // A deny rule, an allow rule and an Ask rule are matches; so is a blocklist hit.
        let rules = [
            Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.5")),
            Rule(id: "allow", action: .allow, destination: Destination(.ip, "203.0.113.6")),
            Rule(id: "ask", action: .ask, destination: Destination(.ip, "203.0.113.7"))
        ]
        var engine = try PolicyEngine(policy: Policy(rules: rules, mode: .silentDeny))
        #expect(engine.evaluate(flow("203.0.113.5")).noRuleMatched == nil)
        #expect(engine.evaluate(flow("203.0.113.6", id: "f2")).noRuleMatched == nil)
        #expect(engine.evaluate(flow("203.0.113.7", id: "f3")).noRuleMatched == nil)
        var listed = Rule(id: "listed", action: .deny, destination: Destination(.domain, "example.com"))
        listed.groupID = "list"
        engine = try PolicyEngine(policy: Policy(rules: [listed], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(engine.evaluate(flow()).noRuleMatched == nil)
        // Filter off: everything is allowed without looking at rules.
        engine = try PolicyEngine(policy: Policy(rules: [], filterEnabled: false))
        #expect(engine.evaluate(flow()).noRuleMatched == nil)
    }
    @Test("a domain rule matches on a label boundary and ignores an asserted name")
    func aDomainRuleMatchesOnALabelBoundaryAndIgnoresAnAssertedName() throws {
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "domain", action: .deny, destination: Destination(.domain, "EXAMPLE.com"))]))
        #expect(engine.evaluate(flow()).action == .deny)
        // Parity rows 11 and 24: the trailing dot is significant, so the dotted spelling is a different key (it used to be stripped).
        engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "dotted", action: .deny, destination: Destination(.domain, "EXAMPLE.com."))]))
        #expect(engine.evaluate(flow()).action == .ask)
        #expect(engine.evaluate(flow(host: "badexample.com")).action == .ask)
        var unverified = flow()
        unverified.verifiedHostnames = []
        unverified.assertedHostname = "api.example.com"
        #expect(engine.evaluate(unverified).action == .ask)
    }
    @Test("a CIDR rule matches its own network and an IPv6 address matches in any spelling")
    func aCIDRRuleMatchesItsOwnNetworkAndAnIPv6AddressMatchesInAnySpelling() throws {
        var engine = try PolicyEngine(
            policy: Policy(rules: [
                Rule(id: "v4", action: .allow, destination: Destination(.cidr, "203.0.113.0/24")),
                Rule(id: "v6", action: .deny, destination: Destination(.cidr, "2001:db8::/32"))
            ]))
        #expect(engine.evaluate(flow()).ruleID == "v4")
        #expect(engine.evaluate(flow("203.0.114.1")).action == .ask)
        #expect(engine.evaluate(flow("2001:db8:1234::1")).ruleID == "v6")
        #expect(engine.evaluate(flow("2001:db9::1")).action == .ask)
        engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "exact", action: .deny, destination: Destination(.ip, "2001:db8::1"))]))
        #expect(engine.evaluate(flow("2001:0db8:0:0:0:0:0:1")).action == .deny)
    }
    @Test("a higher priority rule beats a blocklist entry and the blocklist beats a plain rule")
    func aHigherPriorityRuleBeatsABlocklistEntryAndTheBlocklistBeatsAPlainRule() throws {
        var block = Rule(id: "block", action: .deny, destination: Destination(.domain, "example.com"))
        block.groupID = "list"
        var normal = Rule(id: "normal", action: .allow, destination: Destination(.host, "api.example.com"))
        var engine = try PolicyEngine(policy: Policy(rules: [normal, block], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(engine.evaluate(flow()).ruleID == "block")
        normal.priority = 1
        engine = try PolicyEngine(policy: Policy(rules: [block, normal], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        #expect(engine.evaluate(flow()).ruleID == "normal")
        var ip = Rule(id: "ip", action: .deny, destination: Destination(.ip, "203.0.113.5"))
        ip.priority = 1
        engine = try PolicyEngine(policy: Policy(rules: [normal, ip]))
        #expect(engine.evaluate(flow()).ruleID == "ip")
    }
    @Test("a rule applies only when every one of its constraints holds")
    func aRuleAppliesOnlyWhenEveryOneOfItsConstraintsHolds() throws {
        var rule = Rule(id: "specific", action: .allow)
        rule.process = IdentityPattern(path: flow().process.path, codeIdentifier: "org.example.app", requireTrustedSignature: true)
        rule.helper = IdentityPattern(path: "/usr/bin/helper")
        rule.userID = 501
        rule.direction = .outgoing
        rule.transport = .tcp
        rule.ports = [PortRange(440, 445)]
        rule.profileID = "work"
        var input = flow()
        input.helper = ProcessIdentity(path: "/usr/bin/helper")
        input.profileID = "work"
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(input).action == .allow, "Parity row 6: a trusted signature makes the allow a normal candidate (was: unresolved)")
        input.process.signatureTrusted = false
        let failed = engine.evaluate(input)
        #expect(failed.action == .ask, "Parity row 6: a failed signature check makes the allow non-matching")
        #expect(failed.alternateRuleIDs == ["specific"])
        #expect(failed.selectionStatus != .unresolved)
        input.process.signatureTrusted = true
        rule.process?.requireTrustedSignature = false
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(input).action == .allow)
        rule.process?.requireTrustedSignature = true
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        input.process.signatureTrusted = nil
        #expect(engine.evaluate(input).action == .ask)
        input.process.signatureTrusted = true
        input.userID = 502
        #expect(engine.evaluate(input).action == .ask)
        input.userID = 501
        input.remotePort = 446
        #expect(engine.evaluate(input).action == .ask)
        input.remotePort = 443
        input.profileID = "home"
        #expect(engine.evaluate(input).action == .ask)
        input.profileID = "work"
        input.helper = nil
        #expect(engine.evaluate(input).action == .ask)
    }
    @Test("a lifetime rule applies until its date, token or first use ends it")
    func aLifetimeRuleAppliesUntilItsDateTokenOrFirstUseEndsIt() throws {
        var rule = Rule(id: "once", action: .allow)
        rule.lifetime = Lifetime(.once)
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(flow()).action == .allow)
        #expect(engine.evaluate(flow()).action == .allow, "Same flow callback must be idempotent")
        #expect(engine.evaluate(flow(id: "f2")).action == .ask)
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 100))
        // Parity row 19: a rule is live until deadline < now, so it is still live when they are equal (was: expired).
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(flow()).action == .allow)
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 99))
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(flow()).action == .ask)
        rule.lifetime = Lifetime(.untilProcessExit, token: "pid-start")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        #expect(engine.evaluate(flow()).action == .allow)
        var changed = flow()
        changed.process.instanceID = "reused-pid"
        #expect(engine.evaluate(changed).action == .ask)
        rule.lifetime = Lifetime(.untilLogout, token: "session")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        changed.loginSessionID = "session"
        #expect(engine.evaluate(changed).action == .allow)
        rule.lifetime = Lifetime(.untilRestart, token: "boot")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        changed.bootID = "other"
        #expect(engine.evaluate(changed).action == .ask)
    }
    @Test("the daemon sweep removes every token lifetime and only expired dates")
    func daemonSweepRemovesEveryTokenLifetimeAndOnlyExpiredDates() throws {
        let now = Date(timeIntervalSince1970: 2_000)
        var rules: [Rule] = []
        for kind in LifetimeKindTests.all {
            var rule = Rule(id: "\(kind)", action: .allow)
            rule.lifetime = Lifetime(kind, deadline: kind == .untilDate ? now.addingTimeInterval(-1) : nil, token: kind.requiresToken ? "t" : nil)
            rules.append(rule)
        }
        var engine = try PolicyEngine(policy: Policy(rules: rules))
        #expect(engine.apply(.daemonSweep(now: now)) == ["untilDate", "untilLogin", "untilLogout", "untilProcessExit", "untilRestart"])
    }
    @Test("deciding records nothing and evaluating commits the once rule")
    func decidingRecordsNothingAndEvaluatingCommitsTheOnceRule() throws {
        var once = Rule(id: "once", action: .allow)
        once.lifetime = Lifetime(.once)
        var engine = try PolicyEngine(policy: Policy(rules: [once]))
        let input = flow()
        #expect(engine.decide(input).consumes == "once")
        #expect(engine.decide(input).consumes == "once")
        #expect(engine.evaluate(input).ruleID == "once")
        var other = input
        other.id = "g"
        #expect(engine.decide(other).consumes == nil)
        #expect(engine.evaluate(other).action == .ask)
        #expect(engine.evaluate(input).ruleID == "once", "a repeat of the consuming flow is answered the same way")
    }
    @Test("a disabled group is skipped, presentation flags are carried and the mode decides unmatched flows")
    func aDisabledGroupIsSkippedPresentationFlagsAreCarriedAndTheModeDecidesUnmatchedFlows() throws {
        var rule = Rule(id: "disabled", action: .allow)
        rule.groupID = "off"
        var engine = try PolicyEngine(policy: Policy(rules: [rule], groups: [RuleGroup(id: "off", enabled: false)], mode: .silentDeny))
        #expect(engine.evaluate(flow()).action == .deny)
        rule.groupID = nil
        rule.hideFromMonitor = true
        rule.notify = true
        rule.playSound = true
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        let result = engine.evaluate(flow())
        #expect(result.hideFromMonitor)
        #expect(result.notify)
        #expect(result.playSound)
        engine = try PolicyEngine(policy: Policy(rules: [], mode: .silentAllow))
        #expect(engine.evaluate(flow()).action == .allow)
    }
    @Test("the engine refuses a malformed policy")
    func theEngineRefusesAMalformedPolicy() throws {
        for destination in [
            Destination(.cidr, "2001:db8::/129"), Destination(.cidr, "203.0.113.0/-1"), Destination(.ip, "garbage"), Destination(.domain, "example..com"),
            Destination(.domain, ".example.com"), Destination(.domain, "example.com..")
        ] {
            #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [Rule(id: "bad", action: .allow, destination: destination)])) }
        }
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [Rule(id: "same", action: .allow), Rule(id: "same", action: .deny)])) }
        var rule = Rule(id: "bad", action: .allow)
        rule.ports = [PortRange(500, 400)]
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [rule])) }
    }
    @Test("a policy still evaluates after a JSON round trip")
    func aPolicyStillEvaluatesAfterAJSONRoundTrip() throws {
        let policy = Policy(rules: [Rule(id: "portable", action: .deny, destination: Destination(.domain, "example.com"))])
        let decoded = try JSONDecoder().decode(Policy.self, from: JSONEncoder().encode(policy))
        var engine = try PolicyEngine(policy: decoded)
        #expect(engine.evaluate(flow()).ruleID == "portable")
    }

    /// One rule that must treat a dotted IPv4 address and its IPv4-mapped IPv6 spelling alike.
    struct MappedAddressCase: Sendable, CustomTestStringConvertible {
        let rule: Rule
        let dotted: String
        let expected: Action
        var testDescription: String { "\(rule.id) rule with \(dotted)" }
    }

    /// Pins invariants.md K25 (BUG-CORE-05): an IPv4-mapped IPv6 remote address matches IPv4 rules and address sets
    /// exactly as the dotted address does.
    @Test(
        "an IPv4-mapped IPv6 address matches like the dotted address",
        arguments: [
            MappedAddressCase(rule: Rule(id: "ip", action: .deny, destination: Destination(.ip, "203.0.113.5")), dotted: "203.0.113.5", expected: .deny),
            MappedAddressCase(
                rule: Rule(id: "cidr", action: .deny, destination: Destination(.cidr, "203.0.113.0/24")), dotted: "203.0.113.5", expected: .deny),
            MappedAddressCase(rule: Rule(id: "local", action: .allow, destination: Destination(.localNetwork)), dotted: "192.168.1.5", expected: .allow),
            MappedAddressCase(rule: Rule(id: "multicast", action: .deny, destination: Destination(.multicast)), dotted: "239.1.2.3", expected: .deny),
            MappedAddressCase(rule: Rule(id: "bonjour", action: .allow, destination: Destination(.bonjour)), dotted: "169.254.10.1", expected: .allow)
        ])
    func ipv4MappedIPv6AddressMatchesLikeTheDottedAddress(test: MappedAddressCase) throws {
        func action(_ address: String) throws -> Action {
            var engine = try PolicyEngine(policy: Policy(rules: [test.rule]))
            return engine.evaluate(flow(address)).action
        }
        #expect(try action(test.dotted) == test.expected, "with the dotted address")
        #expect(try action("::ffff:" + test.dotted) == test.expected, "with the mapped address")
    }

    private func action(_ destination: Destination, _ address: String) throws -> Action {
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "r", action: .deny, destination: destination)]))
        return engine.evaluate(flow(address)).action
    }

    /// BUG-CORE-05: a mapped CIDR keeps its meaning (`::ffff:10.0.0.0/104` is `10.0.0.0/8`), and the address list form and the
    /// range form see the mapped address as the dotted one.
    @Test("a mapped address matches IPv4 rules and address lists in either spelling", arguments: ["10.1.2.3", "::ffff:10.1.2.3"])
    func mappedAddressMatchesIPv4RulesAndAddressListsInEitherSpelling(address: String) throws {
        #expect(try action(Destination(.cidr, "::ffff:10.0.0.0/104"), address) == .deny)
        #expect(try action(Destination(.cidr, "10.0.0.0/8"), address) == .deny)
        #expect(try action(Destination(.ip, "::ffff:10.1.2.3"), address) == .deny)
        var list = Destination(.ip)
        list.values = ["192.0.2.1", "10.1.2.0-10.1.2.9"]
        #expect(try action(list, address) == .deny)
    }

    /// BUG-CORE-05: a short mapped prefix stays an IPv6 block, and a mapped address outside an IPv4 rule does not match it.
    @Test("a mapped address outside an IPv4 rule does not match and an IPv6 block keeps its meaning")
    func mappedAddressOutsideAnIPv4RuleDoesNotMatchAndAnIPv6BlockKeepsItsMeaning() throws {
        #expect(try action(Destination(.cidr, "10.0.0.0/8"), "::ffff:11.0.0.1") == .ask)
        #expect(try action(Destination(.cidr, "2001:db8::/32"), "2001:db8::1") == .deny)
        #expect(try action(Destination(.cidr, "2001:db8::/32"), "::ffff:10.1.2.3") == .ask)
    }
}
