import Foundation
import XCTest
@testable import PolicyCore

final class PolicyEngineTests: XCTestCase {
    func flow(_ ip: String = "203.0.113.5", host: String = "api.example.com", id: String = "f1") -> Flow {
        Flow(
            id: id,
            process: ProcessIdentity(
                path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "org.example.app", signatureTrusted: true, instanceID: "pid-start"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: ip, remotePort: 443, verifiedHostnames: [host],
            timestamp: Date(timeIntervalSince1970: 100))
    }
    func testNoRuleMatchedFlagMarksOnlyOperationModeDecisions() throws {
        // No rule: the operation mode decides in every mode, and the decision says so.
        for mode in [OperationMode.interactive, .silentAllow, .silentDeny] {
            var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "other", action: .deny, destination: Destination(.ip, "198.51.100.1"))], mode: mode))
            XCTAssertEqual(engine.evaluate(flow()).noRuleMatched, true, "\(mode)")
        }
        // A deny rule, an allow rule and an Ask rule are matches; so is a blocklist hit.
        let rules = [
            Rule(id: "deny", action: .deny, destination: Destination(.ip, "203.0.113.5")),
            Rule(id: "allow", action: .allow, destination: Destination(.ip, "203.0.113.6")),
            Rule(id: "ask", action: .ask, destination: Destination(.ip, "203.0.113.7"))
        ]
        var engine = try PolicyEngine(policy: Policy(rules: rules, mode: .silentDeny))
        XCTAssertNil(engine.evaluate(flow("203.0.113.5")).noRuleMatched)
        XCTAssertNil(engine.evaluate(flow("203.0.113.6", id: "f2")).noRuleMatched)
        XCTAssertNil(engine.evaluate(flow("203.0.113.7", id: "f3")).noRuleMatched)
        var listed = Rule(id: "listed", action: .deny, destination: Destination(.domain, "example.com"))
        listed.groupID = "list"
        engine = try PolicyEngine(policy: Policy(rules: [listed], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        XCTAssertNil(engine.evaluate(flow()).noRuleMatched)
        // Filter off: everything is allowed without looking at rules.
        engine = try PolicyEngine(policy: Policy(rules: [], filterEnabled: false))
        XCTAssertNil(engine.evaluate(flow()).noRuleMatched)
    }
    func testDomainBoundaryAndUnverifiedNames() throws {
        var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "domain", action: .deny, destination: Destination(.domain, "EXAMPLE.com"))]))
        XCTAssertEqual(engine.evaluate(flow()).action, .deny)
        // Parity rows 11 and 24: the trailing dot is significant, so the dotted spelling is a different key (it used to be stripped).
        engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "dotted", action: .deny, destination: Destination(.domain, "EXAMPLE.com."))]))
        XCTAssertEqual(engine.evaluate(flow()).action, .ask)
        XCTAssertEqual(engine.evaluate(flow(host: "badexample.com")).action, .ask)
        var unverified = flow()
        unverified.verifiedHostnames = []
        unverified.assertedHostname = "api.example.com"
        XCTAssertEqual(engine.evaluate(unverified).action, .ask)
    }
    func testIPv4AndIPv6NetworksAndCanonicalIdentity() throws {
        var engine = try PolicyEngine(
            policy: Policy(rules: [
                Rule(id: "v4", action: .allow, destination: Destination(.cidr, "203.0.113.0/24")),
                Rule(id: "v6", action: .deny, destination: Destination(.cidr, "2001:db8::/32"))
            ]))
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "v4")
        XCTAssertEqual(engine.evaluate(flow("203.0.114.1")).action, .ask)
        XCTAssertEqual(engine.evaluate(flow("2001:db8:1234::1")).ruleID, "v6")
        XCTAssertEqual(engine.evaluate(flow("2001:db9::1")).action, .ask)
        engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "exact", action: .deny, destination: Destination(.ip, "2001:db8::1"))]))
        XCTAssertEqual(engine.evaluate(flow("2001:0db8:0:0:0:0:0:1")).action, .deny)
    }
    func testPriorityAndPrecedenceBlocklistBoundary() throws {
        var block = Rule(id: "block", action: .deny, destination: Destination(.domain, "example.com"))
        block.groupID = "list"
        var normal = Rule(id: "normal", action: .allow, destination: Destination(.host, "api.example.com"))
        var engine = try PolicyEngine(policy: Policy(rules: [normal, block], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "block")
        normal.priority = 1
        engine = try PolicyEngine(policy: Policy(rules: [block, normal], groups: [RuleGroup(id: "list", isBlocklist: true)]))
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "normal")
        var ip = Rule(id: "ip", action: .deny, destination: Destination(.ip, "203.0.113.5"))
        ip.priority = 1
        engine = try PolicyEngine(policy: Policy(rules: [normal, ip]))
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "ip")
    }
    func testAllConstraintsAndTrustedIdentity() throws {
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
        XCTAssertEqual(engine.evaluate(input).action, .allow, "Parity row 6: a trusted signature makes the allow a normal candidate (was: unresolved)")
        input.process.signatureTrusted = false
        let failed = engine.evaluate(input)
        XCTAssertEqual(failed.action, .ask, "Parity row 6: a failed signature check makes the allow non-matching")
        XCTAssertEqual(failed.alternateRuleIDs, ["specific"])
        XCTAssertNotEqual(failed.selectionStatus, .unresolved)
        input.process.signatureTrusted = true
        rule.process?.requireTrustedSignature = false
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.evaluate(input).action, .allow)
        rule.process?.requireTrustedSignature = true
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        input.process.signatureTrusted = nil
        XCTAssertEqual(engine.evaluate(input).action, .ask)
        input.process.signatureTrusted = true
        input.userID = 502
        XCTAssertEqual(engine.evaluate(input).action, .ask)
        input.userID = 501
        input.remotePort = 446
        XCTAssertEqual(engine.evaluate(input).action, .ask)
        input.remotePort = 443
        input.profileID = "home"
        XCTAssertEqual(engine.evaluate(input).action, .ask)
        input.profileID = "work"
        input.helper = nil
        XCTAssertEqual(engine.evaluate(input).action, .ask)
    }
    func testLifetimeTokensAndOnceConsumption() throws {
        var rule = Rule(id: "once", action: .allow)
        rule.lifetime = Lifetime(.once)
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.evaluate(flow()).action, .allow)
        XCTAssertEqual(engine.evaluate(flow()).action, .allow, "Same flow callback must be idempotent")
        XCTAssertEqual(engine.evaluate(flow(id: "f2")).action, .ask)
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 100))
        // Parity row 19: a rule is live until deadline < now, so it is still live when they are equal (was: expired).
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.evaluate(flow()).action, .allow)
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 99))
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.evaluate(flow()).action, .ask)
        rule.lifetime = Lifetime(.untilProcessExit, token: "pid-start")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.evaluate(flow()).action, .allow)
        var changed = flow()
        changed.process.instanceID = "reused-pid"
        XCTAssertEqual(engine.evaluate(changed).action, .ask)
        rule.lifetime = Lifetime(.untilLogout, token: "session")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        changed.loginSessionID = "session"
        XCTAssertEqual(engine.evaluate(changed).action, .allow)
        rule.lifetime = Lifetime(.untilRestart, token: "boot")
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        changed.bootID = "other"
        XCTAssertEqual(engine.evaluate(changed).action, .ask)
    }
    func testDisabledGroupsSideEffectsAndModes() throws {
        var rule = Rule(id: "disabled", action: .allow)
        rule.groupID = "off"
        var engine = try PolicyEngine(policy: Policy(rules: [rule], groups: [RuleGroup(id: "off", enabled: false)], mode: .silentDeny))
        XCTAssertEqual(engine.evaluate(flow()).action, .deny)
        rule.groupID = nil
        rule.hideFromMonitor = true
        rule.notify = true
        rule.playSound = true
        engine = try PolicyEngine(policy: Policy(rules: [rule]))
        let result = engine.evaluate(flow())
        XCTAssertTrue(result.hideFromMonitor)
        XCTAssertTrue(result.notify)
        XCTAssertTrue(result.playSound)
        engine = try PolicyEngine(policy: Policy(rules: [], mode: .silentAllow))
        XCTAssertEqual(engine.evaluate(flow()).action, .allow)
    }
    func testRejectsMalformedPolicy() throws {
        for destination in [
            Destination(.cidr, "2001:db8::/129"), Destination(.cidr, "203.0.113.0/-1"), Destination(.ip, "garbage"), Destination(.domain, "example..com"),
            Destination(.domain, ".example.com"), Destination(.domain, "example.com..")
        ] {
            XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [Rule(id: "bad", action: .allow, destination: destination)])))
        }
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [Rule(id: "same", action: .allow), Rule(id: "same", action: .deny)])))
        var rule = Rule(id: "bad", action: .allow)
        rule.ports = [PortRange(500, 400)]
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [rule])))
    }
    func testJSONRoundTrip() throws {
        let policy = Policy(rules: [Rule(id: "portable", action: .deny, destination: Destination(.domain, "example.com"))])
        let decoded = try JSONDecoder().decode(Policy.self, from: JSONEncoder().encode(policy))
        var engine = try PolicyEngine(policy: decoded)
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "portable")
    }

    /// Pins invariants.md K25 (BUG-CORE-05): an IPv4-mapped IPv6 remote address matches IPv4 rules and address sets
    /// exactly as the dotted address does.
    func testIPv4MappedIPv6AddressMatchesLikeTheDottedAddress() throws {
        func action(_ rule: Rule, _ address: String) throws -> Action {
            var engine = try PolicyEngine(policy: Policy(rules: [rule]))
            return engine.evaluate(flow(address)).action
        }
        let cases: [(Rule, String, Action)] = [
            (Rule(id: "ip", action: .deny, destination: Destination(.ip, "203.0.113.5")), "203.0.113.5", .deny),
            (Rule(id: "cidr", action: .deny, destination: Destination(.cidr, "203.0.113.0/24")), "203.0.113.5", .deny),
            (Rule(id: "local", action: .allow, destination: Destination(.localNetwork)), "192.168.1.5", .allow),
            (Rule(id: "multicast", action: .deny, destination: Destination(.multicast)), "239.1.2.3", .deny),
            (Rule(id: "bonjour", action: .allow, destination: Destination(.bonjour)), "169.254.10.1", .allow)
        ]
        for (rule, dotted, expected) in cases {
            XCTAssertEqual(try action(rule, dotted), expected, "\(rule.id) with the dotted address")
            XCTAssertEqual(try? action(rule, "::ffff:" + dotted), expected, "\(rule.id) with the mapped address")
        }
    }

    /// BUG-CORE-05: a mapped CIDR keeps its meaning (`::ffff:10.0.0.0/104` is `10.0.0.0/8`), a short mapped prefix stays an IPv6 block,
    /// and the address list form and the range form see the mapped address as the dotted one.
    func testMappedAddressesInRulesAndLists() throws {
        func action(_ destination: Destination, _ address: String) throws -> Action {
            var engine = try PolicyEngine(policy: Policy(rules: [Rule(id: "r", action: .deny, destination: destination)]))
            return engine.evaluate(flow(address)).action
        }
        for address in ["10.1.2.3", "::ffff:10.1.2.3"] {
            XCTAssertEqual(try action(Destination(.cidr, "::ffff:10.0.0.0/104"), address), .deny, address)
            XCTAssertEqual(try action(Destination(.cidr, "10.0.0.0/8"), address), .deny, address)
            XCTAssertEqual(try action(Destination(.ip, "::ffff:10.1.2.3"), address), .deny, address)
            var list = Destination(.ip)
            list.values = ["192.0.2.1", "10.1.2.0-10.1.2.9"]
            XCTAssertEqual(try action(list, address), .deny, address)
        }
        XCTAssertEqual(try action(Destination(.cidr, "10.0.0.0/8"), "::ffff:11.0.0.1"), .ask)
        XCTAssertEqual(try action(Destination(.cidr, "2001:db8::/32"), "2001:db8::1"), .deny)
        XCTAssertEqual(try action(Destination(.cidr, "2001:db8::/32"), "::ffff:10.1.2.3"), .ask)
    }
}
