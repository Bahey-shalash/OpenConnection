import Foundation
import Testing
@testable import PolicyCore

/// Spec rows 6, 14 and 21 and the runtime comparison T1 and T2: the operation mode, the filter switch and unverified signatures.
extension PolicyEngineTests {
    @Test("an ask winner follows the silent modes and allow and deny rules do not")
    func anAskWinnerFollowsTheSilentModesAndAllowAndDenyRulesDoNot() throws {
        let ask = hostRule("ask", .ask, "api.example.com")
        var e = try makeEngine([ask], mode: .interactive)
        var result = e.evaluate(rowFlow())
        #expect(result.action == .ask)
        #expect(result.ruleID == "ask")
        e = try makeEngine([ask], mode: .silentAllow)
        #expect(e.evaluate(rowFlow()).action == .allow)
        e = try makeEngine([ask], mode: .silentDeny)
        result = e.evaluate(rowFlow())
        #expect(result.action == .deny)
        #expect(result.selectionStatus == .operationMode)
        #expect(result.ruleID == nil)
        #expect(result.matchingRuleIDs == ["ask"])
        // Allow and Deny rule results are never changed by the mode.
        e = try makeEngine([hostRule("allow", .allow, "api.example.com")], mode: .silentDeny)
        #expect(e.evaluate(rowFlow()).action == .allow)
        e = try makeEngine([hostRule("deny", .deny, "api.example.com")], mode: .silentAllow)
        #expect(e.evaluate(rowFlow()).action == .deny)
    }
    @Test("with the filter off everything is allowed")
    func withTheFilterOffEverythingIsAllowed() throws {
        var e = try makeEngine([hostRule("deny", .deny, "api.example.com")], mode: .silentDeny, filterEnabled: false)
        let result = e.evaluate(rowFlow())
        #expect(result.action == .allow)
        #expect(result.selectionStatus == .filterDisabled)
        e = try makeEngine([hostRule("deny", .deny, "api.example.com")], filterEnabled: true)
        #expect(e.evaluate(rowFlow()).action == .deny)
    }
    // MARK: Runtime comparison against Little Snitch 8015 (VM, 27 October 2026)

    /// T1a/b: two rules identical except the action → the deny rule decides (the allow rule was never credited).
    @Test("two rules identical except the action deny")
    func twoRulesIdenticalExceptTheActionDeny() throws {
        var e = try makeEngine([hostRule("allow", .allow, "api.example.com"), hostRule("deny", .deny, "api.example.com")], mode: .silentAllow)
        #expect(e.evaluate(rowFlow()).action == .deny)
        e = try makeEngine([hostRule("deny", .deny, "api.example.com"), hostRule("allow", .allow, "api.example.com")], mode: .silentAllow)
        #expect(e.evaluate(rowFlow()).action == .deny, "order does not matter")
    }
    /// T2: an ICMP flow (no port) to an address with "deny port 443" and "allow any port" is allowed by the any-port rule; the
    /// port-restricted rule does not match a portless flow. A deny-any rule does apply to ICMP (T2c).
    @Test("a portless ICMP flow skips port restricted rules")
    func aPortlessICMPFlowSkipsPortRestrictedRules() throws {
        var deny443 = Rule(id: "deny443", action: .deny, destination: Destination(.ip, "192.0.2.1"))
        deny443.ports = [PortRange(443)]
        let allowAny = Rule(id: "allowAny", action: .allow, destination: Destination(.ip, "192.0.2.1"))
        var icmp = rowFlow("192.0.2.1", names: nil)
        icmp.transport = .icmp
        icmp.remotePort = nil
        var e = try makeEngine([deny443, allowAny], mode: .silentDeny)
        let result = e.evaluate(icmp)
        #expect(result.action == .allow)
        #expect(result.ruleID == "allowAny")
        e = try makeEngine([Rule(id: "denyAny", action: .deny, destination: Destination(.ip, "192.0.2.2"))], mode: .silentAllow)
        var other = icmp
        other.remoteAddress = "192.0.2.2"
        #expect(e.evaluate(other).action == .deny)
    }
    @Test("an unsatisfied stored requirement alerts only behind the option")
    func anUnsatisfiedStoredRequirementAlertsOnlyBehindTheOption() throws {
        var input = rowFlow()
        input.process.storedRequirement = .unsatisfied
        // Default off: the requirement is ignored.
        var e = try makeEngine([hostRule("allow", .allow, "api.example.com")], mode: .silentAllow)
        #expect(e.evaluate(input).action == .allow)
        var on = PolicyEngine.Options()
        on.alertOnUnsatisfiedStoredRequirement = true
        // T4 (Little Snitch 8015 in the VM): changed code hash under an allow rule → identity alert in Alert and Silent Allow,
        // silent denial in Silent Deny.
        for (rules, mode, expected, label) in [
            ([hostRule("allow", .allow, "api.example.com")], OperationMode.silentAllow, Action.ask, "allow rule, silent allow"),
            ([hostRule("allow", .allow, "api.example.com")], .interactive, .ask, "allow rule, alert mode"),
            ([hostRule("allow", .allow, "api.example.com")], .silentDeny, .deny, "allow rule, silent deny"),
            ([hostRule("ask", .ask, "api.example.com")], .silentAllow, .ask, "ask rule"),
            ([], .silentAllow, .ask, "no match, silent allow"), ([], .silentDeny, .deny, "no match, silent deny")
        ] {
            e = try makeEngine(rules, mode: mode, options: on)
            let result = e.evaluate(input)
            #expect(result.action == expected, "\(label)")
            #expect(result.warnings == [.identityRequirementUnsatisfied], "\(label)")
        }
        e = try makeEngine([hostRule("deny", .deny, "api.example.com")], mode: .silentAllow, options: on)
        #expect(e.evaluate(input).action == .deny, "Deny passes through unchanged")
        // Satisfied, absent or helper-side states.
        e = try makeEngine([], mode: .silentAllow, options: on)
        input.process.storedRequirement = .satisfied
        #expect(e.evaluate(input).action == .allow)
        input.process.storedRequirement = nil
        #expect(e.evaluate(input).action == .allow)
        input.helper = ProcessIdentity(path: "/usr/bin/helper")
        input.helper?.storedRequirement = .unsatisfied
        #expect(e.evaluate(input).action == .ask)
        var plainEngine = try makeEngine([], mode: .silentAllow)
        let plain = plainEngine.evaluate(rowFlow())
        #expect(plain.limitations?.contains(where: { $0.contains("stored code requirements") }) == true)
    }
    @Test("a failed signature is non matching and listed as an alternate")
    func aFailedSignatureIsNonMatchingAndListedAsAnAlternate() throws {
        var input = rowFlow()
        input.process.signatureTrusted = false
        var e = try makeEngine([trustedAllow("trusted")])
        var result = e.evaluate(input)
        #expect(result.action == .ask)
        #expect(result.alternateRuleIDs == ["trusted"])
        #expect(result.selectionStatus == .operationMode)
        #expect(result.matchingRuleIDs.isEmpty)
        // A lower-precedence rule can still win, and a winner drops the alternates.
        e = try makeEngine([trustedAllow("trusted"), Rule(id: "fallback", action: .deny)])
        result = e.evaluate(input)
        #expect(result.action == .deny)
        #expect(result.ruleID == "fallback")
        #expect(result.alternateRuleIDs == nil)
        // Silent modes apply to the no-match result and keep the alternates.
        e = try makeEngine([trustedAllow("trusted")], mode: .silentDeny)
        result = e.evaluate(input)
        #expect(result.action == .deny)
        #expect(result.alternateRuleIDs == ["trusted"])
    }
    @Test("alternates are capped at two, best first, and exclude outranked rules")
    func alternatesAreCappedAtTwoBestFirstAndExcludeOutrankedRules() throws {
        var input = rowFlow()
        input.process.signatureTrusted = false
        var e = try makeEngine([trustedAllow("p0", priority: 0), trustedAllow("p1", priority: 1), trustedAllow("p2", priority: 2)])
        #expect(e.evaluate(input).alternateRuleIDs == ["p2", "p1"])
        var ask = Rule(id: "ask-high", action: .ask, priority: 3)
        ask.destination = Destination(.any)
        e = try makeEngine([trustedAllow("low"), ask])
        let result = e.evaluate(input)
        #expect(result.ruleID == "ask-high")
        #expect(result.alternateRuleIDs == nil, "an alternate outranked by the winner is cleared")
    }
    @Test("a trusted signature matches and an unknown trust stays unresolved")
    func aTrustedSignatureMatchesAndAnUnknownTrustStaysUnresolved() throws {
        var input = rowFlow()
        var e = try makeEngine([trustedAllow("trusted")])
        #expect(e.evaluate(input).ruleID == "trusted")
        input.process.signatureTrusted = nil
        #expect(e.evaluate(input).selectionStatus == .unresolved, "unknown trust stays unresolved")
    }

    // MARK: Row 15
}
