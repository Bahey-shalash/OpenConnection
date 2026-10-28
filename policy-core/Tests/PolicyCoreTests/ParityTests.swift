import Foundation
import XCTest
@testable import PolicyCore

/// Tests for `private research notes`. Each test names the row it covers.
final class ParityTests: XCTestCase {
    private func flow(_ ip: String = "203.0.113.5", names: [String]? = ["api.example.com"], id: String = "f1") -> Flow {
        Flow(
            id: id,
            process: ProcessIdentity(
                path: "/Applications/Example.app/Contents/MacOS/Example", codeIdentifier: "org.example.app", teamIdentifier: "TEAM123456",
                signatureTrusted: true, instanceID: "pid-start"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: ip, remotePort: 443, verifiedHostnames: names,
            timestamp: Date(timeIntervalSince1970: 100))
    }
    private func host(_ id: String, _ action: Action, _ name: String) -> Rule { Rule(id: id, action: action, destination: Destination(.host, name)) }
    private func engine(
        _ rules: [Rule], groups: [RuleGroup] = [], mode: OperationMode = .interactive, filterEnabled: Bool? = nil, local: [String]? = nil,
        broadcast: [String]? = nil, options: PolicyEngine.Options = .init()
    ) throws -> PolicyEngine {
        try PolicyEngine(
            policy: Policy(rules: rules, groups: groups, mode: mode, filterEnabled: filterEnabled, localNetworkAddresses: local, broadcastAddresses: broadcast),
            options: options)
    }

    // MARK: Row 12

    func testRow12ConnectNameIsTheOnlyNameEvaluated() throws {
        var input = flow(names: ["api.example.com", "cdn.example.net"])
        input.connectName = "API.example.com"
        var e = try engine([host("api", .allow, "api.example.com")])
        let result = e.evaluate(input)
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.ruleID, "api")
        XCTAssertNil(result.nameResults)
        XCTAssertNil(result.warnings)
        input.connectName = "cdn.example.net"
        XCTAssertEqual(e.evaluate(input).action, .ask, "the other verified name must not match")
    }
    func testRow12ConsensusAndFirstNameAttribution() throws {
        let names = ["a.example.com", "b.example.com"]
        var e = try engine([host("ra", .allow, "a.example.com"), host("rb", .allow, "b.example.com")])
        var result = e.evaluate(flow(names: names))
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.ruleID, "ra", "the first name supplies attribution")
        XCTAssertEqual(result.nameResults?.map(\.kind), [.allow, .allow])
        e = try engine([host("ra", .deny, "a.example.com"), host("rb", .deny, "b.example.com")])
        XCTAssertEqual(e.evaluate(flow(names: names)).action, .deny)
        e = try engine([host("ra", .ask, "a.example.com"), host("rb", .ask, "b.example.com")], mode: .silentDeny)
        result = e.evaluate(flow(names: names))
        XCTAssertEqual(result.action, .deny, "identical ask results follow the mode")
        XCTAssertNil(result.warnings)
        e = try engine([], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(flow(names: names)).action, .allow)
    }
    func testRow12ContradictionGoesToModeWithWarning() throws {
        let names = ["a.example.com", "b.example.com"]
        let rules = [host("ra", .allow, "a.example.com"), host("rb", .deny, "b.example.com")]
        for (mode, expected) in [(OperationMode.interactive, Action.ask), (.silentAllow, .allow), (.silentDeny, .deny)] {
            var e = try engine(rules, mode: mode)
            let result = e.evaluate(flow(names: names))
            XCTAssertEqual(result.action, expected, "\(mode)")
            XCTAssertEqual(result.warnings, [.contradictoryHostnameResults])
            XCTAssertEqual(result.selectionStatus, .operationMode)
            XCTAssertNil(result.ruleID)
        }
        // ask and no-match are different results, so they also contradict.
        var e = try engine([host("ra", .ask, "a.example.com")], mode: .silentDeny)
        XCTAssertEqual(e.evaluate(flow(names: names)).warnings, [.contradictoryHostnameResults])
    }
    func testRow12InboundFlowsUseOneNamelessEvaluation() throws {
        var input = flow()
        input.direction = .incoming
        var e = try engine([host("api", .allow, "api.example.com")])
        XCTAssertEqual(e.evaluate(input).action, .ask)
        input.connectName = "api.example.com"
        XCTAssertEqual(e.evaluate(input).action, .allow)
    }
    func testRow12AssertedNameIsAdoptedOnlyToDenyAndOnlyIfVerified() throws {
        let names = ["a.example.com", "b.example.com"]
        var input = flow(names: names)
        input.assertedHostname = "a.example.com"
        var e = try engine([host("deny-a", .deny, "a.example.com"), host("allow-b", .allow, "b.example.com")])
        XCTAssertEqual(e.evaluate(input).action, .deny)
        input.assertedHostname = "b.example.com"
        XCTAssertEqual(e.evaluate(input).warnings, [.contradictoryHostnameResults], "an allow from the asserted name is discarded")
        input.assertedHostname = "c.example.com"
        XCTAssertEqual(e.evaluate(input).warnings, [.contradictoryHostnameResults], "a name the DNS cache does not hold is ignored")
        var off = PolicyEngine.Options()
        off.adoptAssertedNameOnlyToDeny = false
        input.assertedHostname = "a.example.com"
        e = try engine([host("deny-a", .deny, "a.example.com"), host("allow-b", .allow, "b.example.com")], options: off)
        XCTAssertEqual(e.evaluate(input).warnings, [.contradictoryHostnameResults])
    }

    // MARK: Row 14

    func testRow14AskWinnersFollowSilentModesButRulesDoNot() throws {
        let ask = host("ask", .ask, "api.example.com")
        var e = try engine([ask], mode: .interactive)
        var result = e.evaluate(flow())
        XCTAssertEqual(result.action, .ask)
        XCTAssertEqual(result.ruleID, "ask")
        e = try engine([ask], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(flow()).action, .allow)
        e = try engine([ask], mode: .silentDeny)
        result = e.evaluate(flow())
        XCTAssertEqual(result.action, .deny)
        XCTAssertEqual(result.selectionStatus, .operationMode)
        XCTAssertNil(result.ruleID)
        XCTAssertEqual(result.matchingRuleIDs, ["ask"])
        // Allow and Deny rule results are never changed by the mode.
        e = try engine([host("allow", .allow, "api.example.com")], mode: .silentDeny)
        XCTAssertEqual(e.evaluate(flow()).action, .allow)
        e = try engine([host("deny", .deny, "api.example.com")], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(flow()).action, .deny)
    }
    func testRow14FilterOffAllowsEverything() throws {
        var e = try engine([host("deny", .deny, "api.example.com")], mode: .silentDeny, filterEnabled: false)
        let result = e.evaluate(flow())
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.selectionStatus, .filterDisabled)
        e = try engine([host("deny", .deny, "api.example.com")], filterEnabled: true)
        XCTAssertEqual(e.evaluate(flow()).action, .deny)
    }
    // MARK: Runtime comparison against Little Snitch 8015 (VM, 27 October 2026)

    /// T1a/b: two rules identical except the action → the deny rule decides (the allow rule was never credited).
    func testT1IdenticalAllowAndDenyRulesDeny() throws {
        var e = try engine([host("allow", .allow, "api.example.com"), host("deny", .deny, "api.example.com")], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(flow()).action, .deny)
        e = try engine([host("deny", .deny, "api.example.com"), host("allow", .allow, "api.example.com")], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(flow()).action, .deny, "order does not matter")
    }
    /// T2: an ICMP flow (no port) to an address with "deny port 443" and "allow any port" is allowed by the any-port rule; the
    /// port-restricted rule does not match a portless flow. A deny-any rule does apply to ICMP (T2c).
    func testT2PortlessICMPSkipsPortRestrictedRules() throws {
        var deny443 = Rule(id: "deny443", action: .deny, destination: Destination(.ip, "192.0.2.1"))
        deny443.ports = [PortRange(443)]
        let allowAny = Rule(id: "allowAny", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        var icmp = flow("192.0.2.1", names: nil)
        icmp.transport = .icmp
        icmp.remotePort = nil
        var e = try engine([deny443, allowAny], mode: .silentDeny)
        let result = e.evaluate(icmp)
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.ruleID, "allowAny")
        e = try engine([Rule(id: "denyAny", action: .deny, destination: Destination(.ip, "192.0.2.2"))], mode: .silentAllow)
        var other = icmp
        other.remoteAddress = "192.0.2.2"
        XCTAssertEqual(e.evaluate(other).action, .deny)
    }
    func testRow21UnsatisfiedStoredRequirementAlertsOnlyBehindTheOption() throws {
        var input = flow()
        input.process.storedRequirement = .unsatisfied
        // Default off: the requirement is ignored.
        var e = try engine([host("allow", .allow, "api.example.com")], mode: .silentAllow)
        XCTAssertEqual(e.evaluate(input).action, .allow)
        var on = PolicyEngine.Options()
        on.alertOnUnsatisfiedStoredRequirement = true
        // T4 (Little Snitch 8015 in the VM): changed code hash under an allow rule → identity alert in Alert and Silent Allow,
        // silent denial in Silent Deny.
        for (rules, mode, expected, label) in [
            ([host("allow", .allow, "api.example.com")], OperationMode.silentAllow, Action.ask, "allow rule, silent allow"),
            ([host("allow", .allow, "api.example.com")], .interactive, .ask, "allow rule, alert mode"),
            ([host("allow", .allow, "api.example.com")], .silentDeny, .deny, "allow rule, silent deny"),
            ([host("ask", .ask, "api.example.com")], .silentAllow, .ask, "ask rule"),
            ([], .silentAllow, .ask, "no match, silent allow"), ([], .silentDeny, .deny, "no match, silent deny")
        ] {
            e = try engine(rules, mode: mode, options: on)
            let result = e.evaluate(input)
            XCTAssertEqual(result.action, expected, label)
            XCTAssertEqual(result.warnings, [.identityRequirementUnsatisfied], label)
        }
        e = try engine([host("deny", .deny, "api.example.com")], mode: .silentAllow, options: on)
        XCTAssertEqual(e.evaluate(input).action, .deny, "Deny passes through unchanged")
        // Satisfied, absent or helper-side states.
        e = try engine([], mode: .silentAllow, options: on)
        input.process.storedRequirement = .satisfied
        XCTAssertEqual(e.evaluate(input).action, .allow)
        input.process.storedRequirement = nil
        XCTAssertEqual(e.evaluate(input).action, .allow)
        input.helper = ProcessIdentity(path: "/usr/bin/helper")
        input.helper?.storedRequirement = .unsatisfied
        XCTAssertEqual(e.evaluate(input).action, .ask)
        var plainEngine = try engine([], mode: .silentAllow)
        let plain = plainEngine.evaluate(flow())
        XCTAssertTrue(plain.limitations?.contains(where: { $0.contains("stored code requirements") }) == true)
    }

    // MARK: Row 6

    private func trustedAllow(_ id: String, priority: Int = 1) -> Rule {
        var rule = Rule(id: id, action: .allow, priority: priority)
        rule.process = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example", requireTrustedSignature: true)
        return rule
    }
    func testRow6FailedSignatureIsNonMatchingAndListedAsAlternate() throws {
        var input = flow()
        input.process.signatureTrusted = false
        var e = try engine([trustedAllow("trusted")])
        var result = e.evaluate(input)
        XCTAssertEqual(result.action, .ask)
        XCTAssertEqual(result.alternateRuleIDs, ["trusted"])
        XCTAssertEqual(result.selectionStatus, .operationMode)
        XCTAssertTrue(result.matchingRuleIDs.isEmpty)
        // A lower-precedence rule can still win, and a winner drops the alternates.
        e = try engine([trustedAllow("trusted"), Rule(id: "fallback", action: .deny)])
        result = e.evaluate(input)
        XCTAssertEqual(result.action, .deny)
        XCTAssertEqual(result.ruleID, "fallback")
        XCTAssertNil(result.alternateRuleIDs)
        // Silent modes apply to the no-match result and keep the alternates.
        e = try engine([trustedAllow("trusted")], mode: .silentDeny)
        result = e.evaluate(input)
        XCTAssertEqual(result.action, .deny)
        XCTAssertEqual(result.alternateRuleIDs, ["trusted"])
    }
    func testRow6AlternatesAreCappedAtTwoBestFirstAndExcludeOutranked() throws {
        var input = flow()
        input.process.signatureTrusted = false
        var e = try engine([trustedAllow("p0", priority: 0), trustedAllow("p1", priority: 1), trustedAllow("p2", priority: 2)])
        XCTAssertEqual(e.evaluate(input).alternateRuleIDs, ["p2", "p1"])
        var ask = Rule(id: "ask-high", action: .ask, priority: 3)
        ask.destination = Destination(.any)
        e = try engine([trustedAllow("low"), ask])
        let result = e.evaluate(input)
        XCTAssertEqual(result.ruleID, "ask-high")
        XCTAssertNil(result.alternateRuleIDs, "an alternate outranked by the winner is cleared")
    }
    func testRow6TrustedAndUnknownTrust() throws {
        var input = flow()
        var e = try engine([trustedAllow("trusted")])
        XCTAssertEqual(e.evaluate(input).ruleID, "trusted")
        input.process.signatureTrusted = nil
        XCTAssertEqual(e.evaluate(input).selectionStatus, .unresolved, "unknown trust stays unresolved")
    }

    // MARK: Row 15

    func testRow15BonjourIsAnAddressSetNotLocalNames() throws {
        var e = try engine([Rule(id: "bonjour", action: .allow, destination: Destination(.bonjour))])
        for address in ["169.254.10.20", "fe80::1", "febf::1"] { XCTAssertEqual(e.evaluate(flow(address, names: nil)).ruleID, "bonjour", address) }
        for address in ["169.255.0.1", "fec0::1", "10.0.0.2", "224.0.0.251"] { XCTAssertEqual(e.evaluate(flow(address, names: nil)).action, .ask, address) }
        XCTAssertEqual(e.evaluate(flow("203.0.113.9", names: ["printer.local"])).action, .ask, "a .local name no longer matches")
    }
    func testRow15MulticastBroadcastAndLocalNetworkSets() throws {
        var e = try engine([Rule(id: "multi", action: .allow, destination: Destination(.multicast))])
        for address in ["224.0.0.1", "239.255.255.255", "ff02::fb", "ff00::1"] {
            XCTAssertEqual(e.evaluate(flow(address, names: nil)).ruleID, "multi", address)
        }
        XCTAssertEqual(e.evaluate(flow("240.0.0.1", names: nil)).action, .ask)
        e = try engine([Rule(id: "local", action: .allow, destination: Destination(.localNetwork))], local: ["100.64.0.0/16", "198.51.100.1-198.51.100.9"])
        for address in [
            "224.0.0.251", "ff01::1", "ff02::1", "ff03::1", "ff05::2", "10.2.0.1", "172.16.0.1", "172.31.255.1", "192.168.7.5", "fd12:3456::1", "169.254.3.3",
            "fe80::9", "100.64.9.9", "198.51.100.5"
        ] {
            XCTAssertEqual(e.evaluate(flow(address, names: nil)).ruleID, "local", address)
        }
        for address in [
            "224.0.1.1", "ff04::1", "172.32.0.1", "172.15.0.1", "192.169.0.1", "11.0.0.1", "fc00::1", "8.8.8.8", "100.65.0.1", "198.51.100.10", "2001:db8::1"
        ] {
            XCTAssertEqual(e.evaluate(flow(address, names: nil)).action, .ask, address)
        }
        // Rows 15 and 25: the adapter flag and interface subnets are not the source of truth.
        var adapter = flow("203.0.113.77", names: nil)
        adapter.isLocalNetwork = true
        XCTAssertEqual(e.evaluate(adapter).action, .ask)
        var legacy = PolicyEngine.Options()
        legacy.adapterLocalNetworkFlagCounts = true
        e = try engine([Rule(id: "local", action: .allow, destination: Destination(.localNetwork))], options: legacy)
        XCTAssertEqual(e.evaluate(adapter).ruleID, "local")
        e = try engine([Rule(id: "bc", action: .allow, destination: Destination(.broadcast))], broadcast: ["192.0.2.255"])
        XCTAssertEqual(e.evaluate(flow("255.255.255.255", names: nil)).ruleID, "bc")
        XCTAssertEqual(e.evaluate(flow("127.255.255.255", names: nil)).ruleID, "bc")
        XCTAssertEqual(e.evaluate(flow("192.0.2.255", names: nil)).ruleID, "bc")
        XCTAssertEqual(e.evaluate(flow("192.0.2.254", names: nil)).action, .ask)
        XCTAssertThrowsError(try engine([], local: ["not-an-address"]))
    }

    // MARK: Rows 1, 2 and 20

    func testRows1And20HideRulesAreASeparateMatcher() throws {
        var hide = Rule(id: "hide", action: .allow, destination: Destination(.domain, "example.com"))
        hide.presentation = .hideFromMonitor
        var e = try engine([hide, host("deny", .deny, "api.example.com")])
        var result = e.evaluate(flow())
        XCTAssertEqual(result.action, .deny, "a hide rule never decides the verdict")
        XCTAssertEqual(result.ruleID, "deny")
        XCTAssertTrue(result.hideFromMonitor)
        XCTAssertEqual(result.hidingRuleIDs, ["hide"])
        result = e.evaluate(flow(names: ["other.test"]))
        XCTAssertFalse(result.hideFromMonitor)
        // A hide rule alone gives no filter match.
        e = try engine([hide], mode: .silentDeny)
        result = e.evaluate(flow())
        XCTAssertEqual(result.action, .deny)
        XCTAssertTrue(result.hideFromMonitor)
        XCTAssertEqual(result.selectionStatus, .operationMode)
        // Disabled rules, disabled groups and other profiles are excluded like filter rules.
        hide.enabled = false
        e = try engine([hide])
        XCTAssertFalse(e.evaluate(flow()).hideFromMonitor)
        hide.enabled = nil
        hide.profileID = "work"
        e = try engine([hide])
        XCTAssertFalse(e.evaluate(flow()).hideFromMonitor)
        var work = flow()
        work.profileID = "work"
        XCTAssertTrue(e.evaluate(work).hideFromMonitor)
    }
    func testRow20NotifyAndSoundFireForEveryMatchFilteredByCondition() throws {
        func presentation(_ id: String, _ kind: PresentationKind, _ condition: NotificationCondition?) -> Rule {
            var rule = Rule(id: id, action: .allow, destination: Destination(.domain, "example.com"))
            rule.presentation = kind
            rule.notificationCondition = condition
            return rule
        }
        let notifications = [
            presentation("n-always", .notify, nil), presentation("n-allow", .notify, .allowedOnly), presentation("n-deny", .notify, .deniedOnly),
            presentation("s-deny", .playSound, .deniedOnly), presentation("s-always", .playSound, .always)
        ]
        var e = try engine(notifications + [host("allow", .allow, "api.example.com")])
        var result = e.evaluate(flow())
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.notifyingRuleIDs, ["n-allow", "n-always"])
        XCTAssertEqual(result.soundRuleIDs, ["s-always"])
        e = try engine(notifications + [host("deny", .deny, "api.example.com")])
        result = e.evaluate(flow())
        XCTAssertEqual(result.notifyingRuleIDs, ["n-always", "n-deny"])
        XCTAssertEqual(result.soundRuleIDs, ["s-always", "s-deny"])
        XCTAssertTrue(result.notify)
        XCTAssertTrue(result.playSound)
        // A pending alert is neither allowed nor denied: only unconditional rules fire.
        e = try engine(notifications)
        result = e.evaluate(flow())
        XCTAssertEqual(result.action, .ask)
        XCTAssertEqual(result.notifyingRuleIDs, ["n-always"])
        XCTAssertEqual(result.soundRuleIDs, ["s-always"])
        // Legacy flags are per-rule entries that fire whether or not their rule wins.
        var loser = host("loser", .allow, "api.example.com")
        loser.notify = true
        var winner = host("winner", .deny, "api.example.com")
        winner.priority = 1
        e = try engine([loser, winner])
        result = e.evaluate(flow())
        XCTAssertEqual(result.ruleID, "winner")
        XCTAssertEqual(result.notifyingRuleIDs, ["loser"])
    }
    func testRow2PresentationEntriesNeverReachBlocklists() throws {
        var rule = Rule(id: "bad", action: .deny, destination: Destination(.domain, "example.com"))
        rule.groupID = "list"
        rule.presentation = .notify
        XCTAssertThrowsError(try engine([rule], groups: [RuleGroup(id: "list", isBlocklist: true)]))
    }

    // MARK: Rows 10 and 11

    func testRow10HostnameNormalizerVectors() {
        XCTAssertEqual(HostnameNormalizer.aceName("bücher.example"), "xn--bcher-kva.example")
        XCTAssertEqual(HostnameNormalizer.aceName("MÜNCHEN.de."), "xn--mnchen-3ya.de.", "row 24: the trailing dot is kept")
        XCTAssertEqual(HostnameNormalizer.aceName("MÜNCHEN.de.", trailingDot: .stripOne), "xn--mnchen-3ya.de")
        XCTAssertEqual(HostnameNormalizer.aceName("Straße.example"), "strasse.example", "IDNA-2003 folds sharp s")
        XCTAssertEqual(HostnameNormalizer.aceName("a\u{200D}b.example"), "ab.example", "nameprep maps joiners to nothing")
        XCTAssertEqual(HostnameNormalizer.aceName("Example.COM"), "example.com")
        XCTAssertEqual(HostnameNormalizer.aceName("xn--bcher-kva.example"), "xn--bcher-kva.example")
        XCTAssertEqual(HostnameNormalizer.aceName("例え.テスト"), "xn--r8jz45g.xn--zckzah")
        XCTAssertEqual(HostnameNormalizer.aceName("ＥＸＡＭＰＬＥ。ｃｏｍ"), "example.com", "fullwidth letters and the ideographic full stop map")
        XCTAssertEqual(HostnameNormalizer.aceName("a_b.example"), "a_b.example")
        XCTAssertEqual(HostnameNormalizer.aceName("ex\u{00AD}ample.com"), "example.com")
        for bad in [
            "", ".", "a..b", ".a", "-a.example", "a-.example", "a b.example", "a/b", "a..", "example.com..", String(repeating: "a", count: 64) + ".example",
            String(repeating: "ü", count: 60) + ".example"
        ] {
            XCTAssertNil(HostnameNormalizer.aceName(bad), bad)
        }
        XCTAssertNil(HostnameNormalizer.aceName(Array(repeating: String(repeating: "a", count: 50), count: 6).joined(separator: ".")))
    }
    func testRows10And11MatchOnACEStrings() throws {
        var e = try engine([Rule(id: "idn", action: .deny, destination: Destination(.domain, "Bücher.Example"))])
        XCTAssertEqual(e.evaluate(flow(names: ["shop.bücher.example"])).action, .deny)
        XCTAssertEqual(e.evaluate(flow(names: ["SHOP.XN--BCHER-KVA.EXAMPLE"])).action, .deny, "unicode and punycode spellings are the same name")
        XCTAssertEqual(e.evaluate(flow(names: ["shop.bücher.example."])).action, .ask, "row 24: a trailing dot is part of the key")
        XCTAssertEqual(e.evaluate(flow(names: ["badbücher.example"])).action, .ask, "row 11: suffix match needs a dot boundary")
        XCTAssertEqual(e.evaluate(flow(names: ["xn--bcher-kva.example.evil.test"])).action, .ask)
        e = try engine([host("underscore", .allow, "_dmarc.example.com")])
        XCTAssertEqual(e.evaluate(flow(names: ["_DMARC.example.com"])).ruleID, "underscore")
        XCTAssertThrowsError(try engine([host("bad", .allow, "exa mple.com")]))
    }
    func testRow10LSRulesImporterAcceptsInternationalisedNames() throws {
        let rule = try LSRulesFixture.importRule(#""process": "any", "remote-hosts": ["Bücher.example", "a_b.example"], "action": "deny""#)
        XCTAssertEqual(rule.destination?.values, ["a_b.example", "xn--bcher-kva.example"])
        let domains = try LSRulesFixture.importText(#"{"name": "t", "denied-remote-domains": ["münchen.de"]}"#)
        XCTAssertEqual(domains.rules.first?.destination?.value, "xn--mnchen-3ya.de")
        let again = try LSRulesFixture.importText(#"{"name": "t", "denied-remote-domains": ["xn--mnchen-3ya.de"]}"#)
        XCTAssertEqual(again.rules.map(\.id), domains.rules.map(\.id), "both spellings give the same rule")
        var e = try PolicyEngine(policy: Policy(rules: [rule], groups: [RuleGroup(id: "g")]))
        XCTAssertEqual(e.evaluate(flow(names: ["bücher.example"])).action, .deny)
        XCTAssertFalse(
            LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "ünï.example""#)).contains { $0.path.hasPrefix("rules[0]") })
        XCTAssertFalse(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "a b.example""#)).isEmpty)
    }

    func testRows11And24TrailingDotIsSignificantUnlessOptedOut() throws {
        var e = try engine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com"))])
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com"])).action, .deny)
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com."])).action, .ask, "example.com. is not example.com")
        e = try engine([Rule(id: "dotted", action: .deny, destination: Destination(.domain, "Example.com."))])
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com."])).action, .deny)
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com"])).action, .ask)
        e = try engine([host("host", .allow, "api.example.com.")])
        XCTAssertEqual(e.evaluate(flow(names: ["API.example.com."])).ruleID, "host")
        XCTAssertEqual(e.evaluate(flow(names: ["api.example.com"])).action, .ask)
        var strip = PolicyEngine.Options()
        strip.trailingDot = .stripOne
        e = try engine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com."))], options: strip)
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com"])).action, .deny, "clone-choice mode strips one dot on both sides")
        XCTAssertEqual(e.evaluate(flow(names: ["a.example.com."])).action, .deny)
        for bad in ["example.com..", ".", ".example.com"] {
            XCTAssertThrowsError(try engine([Rule(id: "bad", action: .deny, destination: Destination(.domain, bad))]), bad)
        }
    }

    // MARK: Rows 22 and 23

    func testRow22BPFTargetRulesAreExcludedFromEveryMatcher() throws {
        var bpf = host("bpf", .deny, "api.example.com")
        bpf.bpfTarget = true
        var hide = host("hide", .allow, "api.example.com")
        hide.presentation = .hideFromMonitor
        hide.bpfTarget = true
        var notify = host("notify", .allow, "api.example.com")
        notify.presentation = .notify
        notify.bpfTarget = true
        var flagged = host("flagged", .allow, "api.example.com")
        flagged.notify = true
        flagged.bpfTarget = true
        var e = try engine([bpf, hide, notify, flagged], mode: .silentAllow)
        let result = e.evaluate(flow())
        XCTAssertEqual(result.selectionStatus, .operationMode)
        XCTAssertTrue(result.matchingRuleIDs.isEmpty)
        XCTAssertFalse(result.hideFromMonitor)
        XCTAssertFalse(result.notify)
        // The .lsrules importer never creates one: bpf rules are skipped and reported.
        let imported = try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote": "bpf", "action": "deny""#))
        XCTAssertTrue(imported.rules.isEmpty)
        XCTAssertTrue(imported.report.findings.contains { $0.kind == .unsupported })
    }
    func testRow23UnapprovedRulesAndBlocklistEntriesStillMatch() throws {
        var normal = host("normal", .deny, "api.example.com")
        normal.isApproved = false
        var entry = Rule(id: "entry", action: .deny, destination: Destination(.domain, "example.com"))
        entry.groupID = "bl"
        entry.isApproved = false
        var e = try engine([normal])
        XCTAssertEqual(e.evaluate(flow()).ruleID, "normal")
        e = try engine([entry], groups: [RuleGroup(id: "bl", isBlocklist: true)])
        let result = e.evaluate(flow())
        XCTAssertEqual(result.action, .deny)
        XCTAssertEqual(result.blocklistHit?.kind, .domain)
    }

    // MARK: Row 13 and 27

    func testRows13And27ProcessAndViaLookupPairs() throws {
        func rule(_ id: String, app: String?, via: String?, _ action: Action = .allow) -> Rule {
            var r = Rule(id: id, action: action)
            if let app { r.process = IdentityPattern(path: app) }
            if let via { r.helper = IdentityPattern(path: via) }
            return r
        }
        let app = flow().process.path
        var viaFlow = flow()
        viaFlow.helper = ProcessIdentity(path: "/usr/bin/helper")
        let direct = flow()
        // (app, via)
        for (r, matchesVia, matchesDirect) in [
            (rule("both", app: app, via: "/usr/bin/helper"), true, false), (rule("app", app: app, via: nil), true, true),
            (rule("viaOnly", app: nil, via: "/usr/bin/helper"), true, false), (rule("any", app: nil, via: nil), true, true),
            (rule("otherVia", app: app, via: "/usr/bin/other"), false, false), (rule("otherApp", app: "/other", via: nil), false, false)
        ] {
            var e = try engine([r], mode: .silentDeny)
            XCTAssertEqual(e.evaluate(viaFlow).ruleID != nil, matchesVia, "\(r.id) through a helper")
            XCTAssertEqual(e.evaluate(direct).ruleID != nil, matchesDirect, "\(r.id) direct")
        }
    }

    // MARK: Row 13

    func testRow13AppGroupAndIdentifierKeys() throws {
        func rule(_ id: String, _ property: String, _ action: Action = .allow) -> Rule {
            var r = Rule(id: id, action: action)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        var input = flow()
        input.process.appGroup = .macOS
        var e = try engine([rule("group", "appGroup.macOS")])
        XCTAssertEqual(e.evaluate(input).ruleID, "group")
        input.process.appGroup = .simulator
        XCTAssertEqual(e.evaluate(input).action, .ask)
        e = try engine([rule("sim", "appGroup.simulator")])
        XCTAssertEqual(e.evaluate(input).ruleID, "sim")
        input.process.appGroup = nil
        XCTAssertEqual(e.evaluate(input).action, .ask, "an executable that offers no group key matches no group rule")
        e = try engine([rule("id", "identifier.TEAM123456/org.example.app")])
        XCTAssertEqual(e.evaluate(input).ruleID, "id")
        input.process.combinedIdentifier = "OTHER/other.app"
        XCTAssertEqual(e.evaluate(input).action, .ask)
        e = try engine([rule("path", input.process.path)])
        XCTAssertEqual(e.evaluate(input).ruleID, "path")
        XCTAssertEqual(ExecutableIdentifyingProperty.rank(rule("x", "appGroup.macOS").process), 3)
        XCTAssertEqual(ExecutableIdentifyingProperty.rank(rule("x", "identifier.T/a").process), 2)
        XCTAssertEqual(ExecutableIdentifyingProperty.rank(rule("x", "/bin/x").process), 1)
        XCTAssertThrowsError(try engine([rule("bad", "appGroup.other")]))
        XCTAssertThrowsError(try engine([rule("bad", "appGroup.")]))
    }
    func testRow13PathRuleOutranksGroupRuleWithKnownRanks() throws {
        func rule(_ id: String, _ property: String, _ action: Action) -> Rule {
            var r = Rule(id: id, action: action)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        var input = flow()
        input.process.appGroup = .macOS
        let path = rule("path", input.process.path, .allow)
        let group = rule("group", "appGroup.macOS", .deny)
        for rules in [[path, group], [group, path]] {
            var e = try engine(rules)
            let result = e.evaluate(input)
            XCTAssertNotEqual(result.selectionStatus, .unresolved, "ranks 1 and 3 are known, so no unknown-class ambiguity")
            XCTAssertNotNil(result.ruleID)
        }
    }

    // MARK: Row 9

    private func list(_ entries: [(String, DestinationKind, String)], group: RuleGroup) -> ([Rule], [RuleGroup]) {
        let rules = entries.map { entry -> Rule in
            var r = Rule(id: entry.0, action: .deny, destination: Destination(entry.1, entry.2))
            r.groupID = group.id
            return r
        }
        return (rules, [group])
    }
    func testRow9DisabledDomainOnlySkipsThatSuffix() throws {
        let entries: [(String, DestinationKind, String)] = [("parent", .domain, "example.com"), ("child", .domain, "a.example.com")]
        var (rules, groups) = list(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["A.example.com"]))
        var e = try engine(rules, groups: groups)
        var result = e.evaluate(flow(names: ["x.a.example.com"]))
        XCTAssertEqual(result.action, .deny, "the shorter enabled suffix still blocks")
        XCTAssertEqual(result.ruleID, "parent")
        XCTAssertEqual(result.blocklistHit, BlocklistHit(kind: .domain, groupID: "bl", entry: "example.com"))
        (rules, groups) = list(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["a.example.com", "example.com"]))
        e = try engine(rules, groups: groups)
        XCTAssertEqual(e.evaluate(flow(names: ["x.a.example.com"])).action, .ask)
        (rules, groups) = list(entries, group: RuleGroup(id: "bl", isBlocklist: true, disabledDomains: ["example.com"]))
        e = try engine(rules, groups: groups)
        result = e.evaluate(flow(names: ["x.a.example.com"]))
        XCTAssertEqual(result.ruleID, "child")
        XCTAssertEqual(e.evaluate(flow(names: ["b.example.com"])).action, .ask)
    }
    func testRow9LongestEnabledSuffixIsTheAttribution() throws {
        let (rules, groups) = list([("parent", .domain, "example.com"), ("child", .domain, "a.example.com")], group: RuleGroup(id: "bl", isBlocklist: true))
        var e = try engine(rules, groups: groups)
        let result = e.evaluate(flow(names: ["x.a.example.com"]))
        XCTAssertEqual(result.ruleID, "child")
        XCTAssertEqual(result.selectionStatus, .mappedComparator)
    }
    func testRow9DisabledHostsAndIPRanges() throws {
        var (rules, groups) = list(
            [("host", .host, "tracker.example"), ("ip", .ip, "203.0.113.5")],
            group: RuleGroup(id: "bl", isBlocklist: true, disabledHosts: ["Tracker.example"], disabledIPRanges: ["203.0.113.5"]))
        var e = try engine(rules, groups: groups)
        XCTAssertEqual(e.evaluate(flow("198.51.100.1", names: ["tracker.example"])).action, .ask)
        XCTAssertEqual(e.evaluate(flow()).action, .ask)
        (rules, groups) = list([("host", .host, "tracker.example"), ("ip", .ip, "203.0.113.5")], group: RuleGroup(id: "bl", isBlocklist: true))
        e = try engine(rules, groups: groups)
        XCTAssertEqual(e.evaluate(flow("198.51.100.1", names: ["tracker.example"])).blocklistHit?.kind, .host)
        XCTAssertEqual(e.evaluate(flow()).blocklistHit?.kind, .ip)
        XCTAssertThrowsError(try engine([], groups: [RuleGroup(id: "plain", disabledDomains: ["x.example"])]))
    }

    /// BUG-CORE-09: disabled address ranges are compared as parsed intervals, and a list-valued rule keeps its enabled values.
    func testDisabledIPRangesMatchByIntervalAndPerValue() throws {
        func action(_ values: [String], disabled: [String], address: String) throws -> Action {
            var destination = Destination(.ip)
            destination.values = values
            let (rules, groups) = list([("ip", .ip, "")], group: RuleGroup(id: "bl", isBlocklist: true, disabledIPRanges: disabled))
            var rule = rules[0]
            rule.destination = destination
            var e = try engine([rule], groups: groups)
            return e.evaluate(flow(address)).action
        }
        // One of two values switched off: only the other still blocks.
        XCTAssertEqual(try action(["203.0.113.5", "198.51.100.7"], disabled: ["203.0.113.5"], address: "203.0.113.5"), .ask)
        XCTAssertEqual(try action(["203.0.113.5", "198.51.100.7"], disabled: ["203.0.113.5"], address: "198.51.100.7"), .deny)
        // The disabled range is written as a CIDR, the rule value as a dash range: same addresses.
        XCTAssertEqual(try action(["203.0.113.0-203.0.113.255"], disabled: ["203.0.113.0/24"], address: "203.0.113.9"), .ask)
        // A disabled block that covers a smaller rule value switches it off; a disabled part of a larger value does not.
        XCTAssertEqual(try action(["203.0.113.64-203.0.113.127"], disabled: ["203.0.113.0/24"], address: "203.0.113.70"), .ask)
        XCTAssertEqual(try action(["203.0.113.0-203.0.113.255"], disabled: ["203.0.113.0/26"], address: "203.0.113.200"), .deny)
        // Nothing disabled that matches: the rule blocks as before.
        XCTAssertEqual(try action(["203.0.113.5"], disabled: ["192.0.2.0/24"], address: "203.0.113.5"), .deny)
    }

    // MARK: Row 19

    func testRow19UntilLoginAndOnceLabelling() throws {
        var rule = Rule(id: "login", action: .allow)
        rule.lifetime = Lifetime(.untilLogin, token: "session-1")
        var input = flow()
        input.loginSessionID = "session-1"
        var e = try engine([rule])
        XCTAssertEqual(e.evaluate(input).action, .allow)
        input.loginSessionID = "session-2"
        XCTAssertEqual(e.evaluate(input).action, .ask)
        rule.lifetime = Lifetime(.untilLogin)
        XCTAssertThrowsError(try engine([rule]))
        XCTAssertFalse(LifetimeKind.once.isVendorLifetime)
        for kind in [LifetimeKind.forever, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin] { XCTAssertTrue(kind.isVendorLifetime) }
    }
    func testRow19ExpiryIsRemoval() throws {
        func rule(_ id: String, _ lifetime: Lifetime?) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.lifetime = lifetime
            return r
        }
        let t = Date(timeIntervalSince1970: 1000)
        var e = try engine([
            rule("early", Lifetime(.untilDate, deadline: t)), rule("late", Lifetime(.untilDate, deadline: t.addingTimeInterval(60))), rule("forever", nil)
        ])
        XCTAssertEqual(e.nextExpiry, t)
        XCTAssertEqual(e.apply(.timeAdvanced(to: t)), [], "a rule whose deadline equals now is still live")
        XCTAssertEqual(e.apply(.timeAdvanced(to: t.addingTimeInterval(1))), ["early"])
        XCTAssertEqual(e.nextExpiry, t.addingTimeInterval(60))
        XCTAssertEqual(e.apply(.timeAdvanced(to: t.addingTimeInterval(61))), ["late"])
        XCTAssertNil(e.nextExpiry)
        var input = flow()
        input.timestamp = t
        XCTAssertEqual(e.evaluate(input).ruleID, "forever")
    }
    func testRow19TokenRemovalsAndSweep() throws {
        func rule(_ id: String, _ kind: LifetimeKind, _ token: String? = nil, deadline: Date? = nil) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.lifetime = Lifetime(kind, deadline: deadline, token: token)
            return r
        }
        let rules = [
            rule("quit", .untilProcessExit, "p1"), rule("quit2", .untilProcessExit, "p2"), rule("login", .untilLogin, "s"), rule("logout", .untilLogout, "s"),
            rule("restart", .untilRestart, "b"),
            rule("date", .untilDate, deadline: Date(timeIntervalSince1970: 50)), rule("once", .once), Rule(id: "forever", action: .allow)
        ]
        var e = try engine(rules)
        XCTAssertEqual(e.apply(.processExited(instanceID: "p1")), ["quit"])
        XCTAssertEqual(e.apply(.loggedOut(sessionID: "other")), [])
        XCTAssertEqual(e.apply(.loggedOut(sessionID: "s")), ["logout"])
        XCTAssertEqual(e.apply(.clientConnected), ["login"])
        XCTAssertEqual(e.apply(.restarted), ["restart"])
        e = try engine(rules)
        XCTAssertEqual(e.apply(.daemonSweep(now: Date(timeIntervalSince1970: 100))), ["date", "login", "logout", "quit", "quit2", "restart"])
        XCTAssertEqual(e.apply(.daemonSweep(now: Date(timeIntervalSince1970: 100))), [])
    }

    // MARK: Rows 5, 16 and 17

    func testRows5And16And17ImportLimits() throws {
        XCTAssertEqual(VendorValueLimits.priorityRange, 0...4)
        XCTAssertFalse(VendorValueLimits.isVendorInternalPriority(1))
        XCTAssertTrue(VendorValueLimits.isVendorInternalPriority(2))
        XCTAssertTrue(VendorValueLimits.isVendorInternalPriority(4))
        var rule = Rule(id: "r", action: .allow, priority: 4)
        XCTAssertNoThrow(try VendorValueLimits.validateImported(rule))
        for priority in [-1, 5, 100] {
            rule.priority = priority
            XCTAssertThrowsError(try VendorValueLimits.validateImported(rule), "\(priority)")
        }
        XCTAssertEqual(try VendorValueLimits.direction(vendorValue: 0), .incoming)
        XCTAssertEqual(try VendorValueLimits.direction(vendorValue: 1), .outgoing)
        XCTAssertNil(try VendorValueLimits.direction(vendorValue: 2), "Both maps to nil")
        XCTAssertThrowsError(try VendorValueLimits.direction(vendorValue: 3))
        XCTAssertNil(VendorValueLimits.protocolNumber(vendorValue: 0))
        XCTAssertNil(VendorValueLimits.protocolNumber(vendorValue: 256))
        XCTAssertEqual(VendorValueLimits.protocolNumber(vendorValue: 255), 255)
        rule.priority = 0
        rule.protocolNumber = 300
        XCTAssertThrowsError(try VendorValueLimits.validateImported(rule))
        // Merging through the shared importer enforces the same limits.
        var imported = Rule(id: "p", action: .deny, priority: 7, destination: Destination(.domain, "example.com"))
        let base = Policy(rules: [], groups: [RuleGroup(id: "g")])
        XCTAssertThrowsError(try RuleImporter.merge([imported], into: base, groupID: "g", strategy: .retainExisting))
        imported.priority = 3
        XCTAssertEqual(try RuleImporter.merge([imported], into: base, groupID: "g", strategy: .retainExisting).rules.count, 1)
        XCTAssertThrowsError(try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "protocol": "256""#)))
    }

    // MARK: Resolver endpoints (hostname-configured resolvers)

    func testResolverEndpointKeepsServerNameAndBootstrapAddress() throws {
        let numeric = try DNSResolverEndpoint(address: "2001:0db8::53")
        XCTAssertNil(numeric.serverName)
        XCTAssertEqual(numeric.address, "2001:db8::53")
        let named = try DNSResolverEndpoint(serverName: "DoT.Example.", port: 853, transport: .tls)
        XCTAssertEqual(named.serverName, "dot.example")
        XCTAssertNil(named.bootstrapAddress)
        XCTAssertEqual(named.address, DNSResolverEndpoint.unspecifiedAddress)
        let bootstrapped = try DNSResolverEndpoint(serverName: "dot.example", bootstrapAddress: "192.0.2.53", port: 853, transport: .tls)
        XCTAssertEqual(bootstrapped.address, "192.0.2.53")
        XCTAssertNotEqual(bootstrapped, named)
        XCTAssertEqual(try DNSResolverEndpoint(hostOrAddress: "DOT.example", bootstrapAddress: "192.0.2.53", port: 853, transport: .tls), bootstrapped)
        XCTAssertEqual(try DNSResolverEndpoint(hostOrAddress: "192.0.2.53"), try DNSResolverEndpoint(address: "192.0.2.53"))
        XCTAssertEqual(try DNSResolverEndpoint(hostOrAddress: "192.0.2.53", bootstrapAddress: "192.0.2.53").serverName, nil)
        XCTAssertNotEqual(try DNSResolverEndpoint(serverName: "other.example", port: 853, transport: .tls), named)
        XCTAssertNotEqual(try DNSResolverEndpoint(address: "0.0.0.0", port: 853, transport: .tls), named, "a named resolver is not the 0.0.0.0 placeholder")
        XCTAssertEqual(try DNSResolverEndpoint(serverName: "bücher.example").serverName, "xn--bcher-kva.example")
        XCTAssertThrowsError(try DNSResolverEndpoint(hostOrAddress: "192.0.2.53", bootstrapAddress: "192.0.2.54"))
        XCTAssertThrowsError(try DNSResolverEndpoint(serverName: "dot.example", bootstrapAddress: "not-an-ip"))
        XCTAssertThrowsError(try DNSResolverEndpoint(serverName: "192.0.2.53"))
        XCTAssertThrowsError(try DNSResolverEndpoint(serverName: "", port: 853))
        XCTAssertThrowsError(try DNSResolverEndpoint(serverName: "dot.example", port: 0))
        XCTAssertThrowsError(try DNSResolverEndpoint(address: "dot.example"))
    }
}
