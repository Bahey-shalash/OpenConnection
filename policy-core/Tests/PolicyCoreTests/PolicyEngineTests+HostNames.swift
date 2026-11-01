import Foundation
import Testing
@testable import PolicyCore

/// Spec rows 10, 11, 12 and 24: which host name the engine evaluates, how names are compared and what a contradiction does.
extension PolicyEngineTests {
    @Test("the connect name is the only name evaluated")
    func theConnectNameIsTheOnlyNameEvaluated() throws {
        var input = rowFlow(names: ["api.example.com", "cdn.example.net"])
        input.connectName = "API.example.com"
        var e = try makeEngine([hostRule("api", .allow, "api.example.com")])
        let result = e.evaluate(input)
        #expect(result.action == .allow)
        #expect(result.ruleID == "api")
        #expect(result.nameResults == nil)
        #expect(result.warnings == nil)
        input.connectName = "cdn.example.net"
        #expect(e.evaluate(input).action == .ask, "the other verified name must not match")
    }
    @Test("names that agree give one verdict and the first name supplies the attribution")
    func namesThatAgreeGiveOneVerdictAndTheFirstNameSuppliesTheAttribution() throws {
        let names = ["a.example.com", "b.example.com"]
        var e = try makeEngine([hostRule("ra", .allow, "a.example.com"), hostRule("rb", .allow, "b.example.com")])
        var result = e.evaluate(rowFlow(names: names))
        #expect(result.action == .allow)
        #expect(result.ruleID == "ra", "the first name supplies attribution")
        #expect(result.nameResults?.map(\.kind) == [.allow, .allow])
        e = try makeEngine([hostRule("ra", .deny, "a.example.com"), hostRule("rb", .deny, "b.example.com")])
        #expect(e.evaluate(rowFlow(names: names)).action == .deny)
        e = try makeEngine([hostRule("ra", .ask, "a.example.com"), hostRule("rb", .ask, "b.example.com")], mode: .silentDeny)
        result = e.evaluate(rowFlow(names: names))
        #expect(result.action == .deny, "identical ask results follow the mode")
        #expect(result.warnings == nil)
        e = try makeEngine([], mode: .silentAllow)
        #expect(e.evaluate(rowFlow(names: names)).action == .allow)
    }
    @Test("names that contradict go to the operation mode with a warning")
    func namesThatContradictGoToTheOperationModeWithAWarning() throws {
        let names = ["a.example.com", "b.example.com"]
        let rules = [hostRule("ra", .allow, "a.example.com"), hostRule("rb", .deny, "b.example.com")]
        for (mode, expected) in [(OperationMode.interactive, Action.ask), (.silentAllow, .allow), (.silentDeny, .deny)] {
            var e = try makeEngine(rules, mode: mode)
            let result = e.evaluate(rowFlow(names: names))
            #expect(result.action == expected, "\(mode)")
            #expect(result.warnings == [.contradictoryHostnameResults])
            #expect(result.selectionStatus == .operationMode)
            #expect(result.ruleID == nil)
        }
        // ask and no-match are different results, so they also contradict.
        var e = try makeEngine([hostRule("ra", .ask, "a.example.com")], mode: .silentDeny)
        #expect(e.evaluate(rowFlow(names: names)).warnings == [.contradictoryHostnameResults])
    }
    @Test("an inbound flow is evaluated once without a name")
    func anInboundFlowIsEvaluatedOnceWithoutAName() throws {
        var input = rowFlow()
        input.direction = .incoming
        var e = try makeEngine([hostRule("api", .allow, "api.example.com")])
        #expect(e.evaluate(input).action == .ask)
        input.connectName = "api.example.com"
        #expect(e.evaluate(input).action == .allow)
    }
    @Test("an asserted name is adopted only to deny and only if verified")
    func anAssertedNameIsAdoptedOnlyToDenyAndOnlyIfVerified() throws {
        let names = ["a.example.com", "b.example.com"]
        var input = rowFlow(names: names)
        input.assertedHostname = "a.example.com"
        var e = try makeEngine([hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")])
        #expect(e.evaluate(input).action == .deny)
        input.assertedHostname = "b.example.com"
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults], "an allow from the asserted name is discarded")
        input.assertedHostname = "c.example.com"
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults], "a name the DNS cache does not hold is ignored")
        var off = PolicyEngine.Options()
        off.adoptAssertedNameOnlyToDeny = false
        input.assertedHostname = "a.example.com"
        e = try makeEngine([hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")], options: off)
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults])
    }

    // MARK: Row 14

    @Test("rules match on ACE strings")
    func rulesMatchOnACEStrings() throws {
        var e = try makeEngine([Rule(id: "idn", action: .deny, destination: Destination(.domain, "Bücher.Example"))])
        #expect(e.evaluate(rowFlow(names: ["shop.bücher.example"])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["SHOP.XN--BCHER-KVA.EXAMPLE"])).action == .deny, "unicode and punycode spellings are the same name")
        #expect(e.evaluate(rowFlow(names: ["shop.bücher.example."])).action == .ask, "row 24: a trailing dot is part of the key")
        #expect(e.evaluate(rowFlow(names: ["badbücher.example"])).action == .ask, "row 11: suffix match needs a dot boundary")
        #expect(e.evaluate(rowFlow(names: ["xn--bcher-kva.example.evil.test"])).action == .ask)
        e = try makeEngine([hostRule("underscore", .allow, "_dmarc.example.com")])
        #expect(e.evaluate(rowFlow(names: ["_DMARC.example.com"])).ruleID == "underscore")
        #expect(throws: (any Error).self) { try makeEngine([hostRule("bad", .allow, "exa mple.com")]) }
    }
    @Test("a trailing dot is significant unless opted out")
    func aTrailingDotIsSignificantUnlessOptedOut() throws {
        var e = try makeEngine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com"))])
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .ask, "example.com. is not example.com")
        e = try makeEngine([Rule(id: "dotted", action: .deny, destination: Destination(.domain, "Example.com."))])
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .ask)
        e = try makeEngine([hostRule("host", .allow, "api.example.com.")])
        #expect(e.evaluate(rowFlow(names: ["API.example.com."])).ruleID == "host")
        #expect(e.evaluate(rowFlow(names: ["api.example.com"])).action == .ask)
        var strip = PolicyEngine.Options()
        strip.trailingDot = .stripOne
        e = try makeEngine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com."))], options: strip)
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .deny, "clone-choice mode strips one dot on both sides")
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .deny)
        for bad in ["example.com..", ".", ".example.com"] {
            #expect(throws: (any Error).self, "\(bad)") { try makeEngine([Rule(id: "bad", action: .deny, destination: Destination(.domain, bad))]) }
        }
    }

    // MARK: Rows 22 and 23
}
