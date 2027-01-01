import Foundation
import Testing
@testable import PolicyCore

/// Which host name the engine evaluates, how names are compared and what a contradiction does.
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
    @Test("an asserted name is adopted only to deny")
    func anAssertedNameIsAdoptedOnlyToDeny() throws {
        let names = ["a.example.com", "b.example.com"]
        var input = rowFlow(names: names)
        input.assertedHostname = "a.example.com"
        var e = try makeEngine([hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")])
        #expect(e.evaluate(input).action == .deny)
        input.assertedHostname = "b.example.com"
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults], "an allow from the asserted name is discarded")
        input.assertedHostname = "c.example.com"
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults], "a name without a deny changes nothing")
        var off = PolicyEngine.Options()
        off.adoptAssertedNameOnlyToDeny = false
        input.assertedHostname = "a.example.com"
        e = try makeEngine([hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")], options: off)
        #expect(e.evaluate(input).warnings == [.contradictoryHostnameResults])
    }

    /// Found in the test VM: macOS answered the lookup from its cache, so no name was verified, and curl reached the denied site.
    @Test("a denied name blocks the connection although no lookup of the program was seen, and an allowed one gives no access")
    func anAssertedNameNeedsNoVerificationToDeny() throws {
        let rules = [hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")]
        var e = try makeEngine(rules, mode: .silentAllow)
        var input = rowFlow(names: [])
        input.assertedHostname = "a.example.com"
        #expect(e.evaluate(input).ruleID == "deny-a")
        input.id = "f2"
        input.assertedHostname = "b.example.com"
        e = try makeEngine(rules, mode: .silentDeny)
        #expect(e.evaluate(input).action == .deny)
        #expect(e.evaluate(input).ruleID == nil)
    }

    /// Found in the test VM: one UDP socket for several servers gives no name, so a blocked server answered.
    @Test("a suspected name can only deny, any of them can for UDP, and the name macOS reports goes first")
    func aSuspectedNameCanOnlyDeny() throws {
        let rules = [hostRule("deny-a", .deny, "a.example.com"), hostRule("allow-b", .allow, "b.example.com")]
        var e = try makeEngine(rules, mode: .silentAllow)
        var input = rowFlow(names: [])
        input.transport = .udp
        input.suspectedHostnames = ["b.example.com", "A.example.com."]
        #expect(e.evaluate(input).ruleID == "deny-a")
        input.assertedHostname = "c.example.com"
        #expect(e.evaluate(input).action == .allow, "macOS says which of the names was meant")
        input.assertedHostname = nil
        input.suspectedHostnames = ["b.example.com"]
        e = try makeEngine(rules, mode: .silentDeny)
        let decision = e.evaluate(input)
        #expect(decision.action == .deny && decision.ruleID == nil, "an allow rule needs a confirmed name")
    }

    /// Found in the test VM: a program that connected a minute after its lookup reached a blocked site, because macOS no longer named it.
    @Test("a TCP connection nobody names is denied when every site known at its address is, and not when one of them is not")
    func aNamelessTCPConnectionIsDeniedWhenEverySiteAtItsAddressIs() throws {
        let rules = [hostRule("deny-a", .deny, "a.example.com"), hostRule("deny-b", .deny, "b.example.com")]
        func decision(_ names: [String]) throws -> Decision {
            var engine = try makeEngine(rules, mode: .silentAllow)
            var input = rowFlow(names: [])
            input.transport = .tcp
            input.suspectedHostnames = names
            return engine.evaluate(input)
        }
        #expect(try decision(["a.example.com"]).ruleID == "deny-a")
        #expect(try decision(["A.example.com."]).deniedHostname == "a.example.com")
        #expect(try decision(["a.example.com", "c.example.com"]).deniedHostname == nil)
        #expect(try decision(["b.example.com", "a.example.com"]).ruleID == "deny-b", "the site seen last is named as the reason")
        #expect(try decision(["a.example.com", "c.example.com"]).action == .allow, "it may be the other site")
        #expect(try decision(["c.example.com", "a.example.com"]).action == .allow)
        #expect(try decision([]).action == .allow)
    }

    @Test("only a rule for a site says which site was refused")
    func onlyARuleForASiteSaysWhichSiteWasRefused() throws {
        var input = rowFlow(names: [])
        input.suspectedHostnames = ["a.example.com"]
        var everything = try makeEngine([Rule(id: "all", action: .deny)], mode: .silentAllow)
        let decision = everything.evaluate(input)
        #expect(decision.action == .deny && decision.deniedHostname == nil, "the site had no part in it")
        var site = try makeEngine([hostRule("deny-a", .deny, "a.example.com")], mode: .silentAllow)
        #expect(site.evaluate(rowFlow(names: ["a.example.com"])).deniedHostname == nil, "the connection has its own name")
    }

    /// Found in the test VM: a blocked site stood in the history as 0.0.0.0, the answer its lookup got, and Allow made a rule for that number.
    @Test("a site refused under the name macOS reported is said by that name")
    func aSiteRefusedUnderTheReportedNameIsNamed() throws {
        var input = rowFlow("0.0.0.0", names: [])
        input.assertedHostname = "www.a.example.com"
        var site = try makeEngine([hostRule("deny-a", .deny, "www.a.example.com")], mode: .silentAllow)
        #expect(site.evaluate(input).deniedHostname == "www.a.example.com")
        input.assertedHostname = "c.example.com"
        #expect(site.evaluate(input).deniedHostname == nil, "a name no rule refused stays a claim")
    }

    // MARK: Operation mode

    @Test("rules match on ACE strings")
    func rulesMatchOnACEStrings() throws {
        var e = try makeEngine([Rule(id: "idn", action: .deny, destination: Destination(.domain, "Bücher.Example"))])
        #expect(e.evaluate(rowFlow(names: ["shop.bücher.example"])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["SHOP.XN--BCHER-KVA.EXAMPLE"])).action == .deny, "unicode and punycode spellings are the same name")
        #expect(e.evaluate(rowFlow(names: ["shop.bücher.example."])).action == .deny, "the root dot does not make it another host")
        #expect(e.evaluate(rowFlow(names: ["badbücher.example"])).action == .ask, "suffix match needs a dot boundary")
        #expect(e.evaluate(rowFlow(names: ["xn--bcher-kva.example.evil.test"])).action == .ask)
        e = try makeEngine([hostRule("underscore", .allow, "_dmarc.example.com")])
        #expect(e.evaluate(rowFlow(names: ["_DMARC.example.com"])).ruleID == "underscore")
        #expect(throws: (any Error).self) { try makeEngine([hostRule("bad", .allow, "exa mple.com")]) }
    }
    /// The filter reports the name a program connects to as the program wrote it. On an address shared by two sites the name decides, and
    /// "b.example.com." was not recognised as the denied one.
    @Test("a program cannot step around a rule by adding a dot to the name")
    func aProgramCannotStepAroundARuleByAddingADotToTheName() throws {
        var e = try makeEngine([hostRule("allow-a", .allow, "a.example.com"), hostRule("deny-b", .deny, "b.example.com")])
        var input = rowFlow(names: ["a.example.com", "b.example.com"])
        for name in ["b.example.com", "b.example.com.", "B.Example.COM."] {
            input.assertedHostname = name
            #expect(e.evaluate(input).ruleID == "deny-b", "\(name)")
        }
        input.assertedHostname = nil
        input.connectName = "b.example.com."
        #expect(e.evaluate(input).action == .deny)
    }
    /// Such a label is no host name for the normaliser, but DNS resolves it and programs connect to it.
    @Test("a dot after a name with an odd label does not step around a rule for its domain")
    func aDotAfterANameWithAnOddLabelDoesNotStepAroundARule() throws {
        var e = try makeEngine([Rule(id: "deny", action: .deny, destination: Destination(.domain, "example.com"))], mode: .silentAllow)
        for name in ["-a.example.com", "-a.example.com.", "A-.Example.com.", "a b.example.com."] {
            var input = rowFlow(names: [])
            input.assertedHostname = name
            #expect(e.evaluate(input).action == .deny, "\(name)")
            #expect(e.evaluate(rowFlow(names: [name])).action == .deny, "\(name)")
        }
    }
    @Test("an odd name of another domain is not taken for one below the rule's domain, with a dot at the end or without")
    func anOddNameOfAnotherDomainIsNotTakenForOneBelowTheRulesDomain() throws {
        var e = try makeEngine([Rule(id: "deny", action: .deny, destination: Destination(.domain, "example.com"))], mode: .silentAllow)
        for name in ["-a.notexample.com", "-a.example.com.evil.test", "-a.com", "", ".", "..", "..."] {
            for spelling in [name, name + "."] {
                var input = rowFlow(names: [])
                input.assertedHostname = spelling
                #expect(e.evaluate(input).action == .allow, "reported \(spelling)")
                #expect(e.evaluate(rowFlow(names: [spelling])).action == .allow, "looked up \(spelling)")
            }
        }
    }
    @Test("an allow rule treats an odd name with a dot at the end like the one without")
    func anAllowRuleTreatsAnOddNameWithADotLikeTheOneWithout() throws {
        var e = try makeEngine([Rule(id: "allow", action: .allow, destination: Destination(.domain, "example.com"))], mode: .silentDeny)
        for spelling in ["-a.example.com", "-a.example.com."] {
            #expect(e.evaluate(rowFlow(names: [spelling])).ruleID == "allow", "\(spelling)")
            var input = rowFlow(names: [])
            input.assertedHostname = spelling
            #expect(e.evaluate(input).action == .deny, "a name the program only claims gives no access: \(spelling)")
        }
        for spelling in ["-a.notexample.com", "-a.notexample.com.", "-a.example.com.evil.test."] {
            #expect(e.evaluate(rowFlow(names: [spelling])).action == .deny, "\(spelling)")
        }
    }
    @Test("a trailing dot is significant in Little Snitch's way of matching")
    func aTrailingDotIsSignificantInLittleSnitchsWayOfMatching() throws {
        var significant = PolicyEngine.Options()
        significant.trailingDot = .significant
        var e = try makeEngine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com"))], options: significant)
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .ask, "example.com. is not example.com")
        e = try makeEngine([Rule(id: "dotted", action: .deny, destination: Destination(.domain, "Example.com."))], options: significant)
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .deny)
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .ask)
        e = try makeEngine([hostRule("host", .allow, "api.example.com.")], options: significant)
        #expect(e.evaluate(rowFlow(names: ["API.example.com."])).ruleID == "host")
        #expect(e.evaluate(rowFlow(names: ["api.example.com"])).action == .ask)
        e = try makeEngine([Rule(id: "plain", action: .deny, destination: Destination(.domain, "example.com."))])
        #expect(e.evaluate(rowFlow(names: ["a.example.com"])).action == .deny, "the default strips one dot on both sides")
        #expect(e.evaluate(rowFlow(names: ["a.example.com."])).action == .deny)
        for bad in ["example.com..", ".", ".example.com"] {
            #expect(throws: (any Error).self, "\(bad)") { try makeEngine([Rule(id: "bad", action: .deny, destination: Destination(.domain, bad))]) }
        }
    }

    // MARK: BPF targets and unapproved rules
}
