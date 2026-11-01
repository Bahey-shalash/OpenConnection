import Foundation
import Testing
@testable import PolicyCore

/// The recovered selection rules of `PolicyEngine`: which rule is credited when several match, and what an unknown fact does.
extension PolicyEngineTests {
    private struct Corpus: Decodable { let cases: [Case] }
    fileprivate struct Case: Decodable, Sendable, CustomTestStringConvertible {
        let name: String
        let rules: [Rule]
        let groups: [RuleGroup]?
        let expectedRuleID: String
        let expectedAction: Action
        var testDescription: String { name }

        /// The committed corpus; empty when it cannot be read, which `corpusHasTwelveCases` reports.
        static let all: [Case] = {
            guard let url = Bundle.module.url(forResource: "precedence-selection-cases", withExtension: "json", subdirectory: "Fixtures"),
                let data = try? Data(contentsOf: url), let corpus = try? JSONDecoder().decode(Corpus.self, from: data)
            else { return [] }
            return corpus.cases
        }()
    }
    private func precedenceFlow() -> Flow {
        Flow(
            id: "flow", process: ProcessIdentity(path: "/app", codeIdentifier: "example.app"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["api.example.com"], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
    }
    @Test("the recovered selection corpus holds twelve cases")
    func precedenceSelectionCorpusHoldsTwelveCases() {
        #expect(Case.all.count == 12)
    }
    @Test("the recovered selection corpus picks the same rule in both input orders", arguments: Case.all)
    fileprivate func precedenceSelectionCorpusPicksTheSameRuleInBothInputOrders(test: Case) throws {
        for rules in [test.rules, Array(test.rules.reversed())] {
            var engine = try PolicyEngine(policy: Policy(rules: rules, groups: test.groups ?? []))
            let result = engine.evaluate(precedenceFlow())
            #expect(result.action == test.expectedAction)
            #expect(result.ruleID == test.expectedRuleID)
            #expect(result.selectionStatus == .mappedComparator)
        }
    }
    @Test("equal verdicts credit the first rule in list order and not the lower ID")
    func equalVerdictsCreditTheFirstRuleInListOrderAndNotTheLowerID() throws {
        var a = Rule(id: "a", action: .allow)
        a.hideFromMonitor = true
        let z = Rule(id: "z", action: .allow)
        for rules in [[a, z], [z, a]] {
            var engine = try PolicyEngine(policy: Policy(rules: rules))
            let result = engine.evaluate(precedenceFlow())
            #expect(result.action == .allow)
            #expect(result.ruleID == rules[0].id, "the first rule in list order is credited, as the vendor did (T1c), not the lower ID")
            #expect(result.selectionStatus == .ambiguousAttribution)
            #expect(result.unresolvedRuleIDs == ["a", "z"])
            // Parity rows 1 and 20: a presentation flag is a separate matcher entry that fires whenever its rule
            // matches, so it no longer depends on winning the filter decision (this expectation was `false` before).
            #expect(result.hideFromMonitor)
            #expect(result.hidingRuleIDs == ["a"])
        }
    }
    @Test("an unknown executable pattern class is neither a count nor an ID tie")
    func anUnknownExecutablePatternClassIsNeitherACountNorAnIDTie() throws {
        var path = Rule(id: "a-path", action: .allow)
        path.process = IdentityPattern(path: "/app")
        var code = Rule(id: "z-code", action: .deny)
        code.process = IdentityPattern(codeIdentifier: "example.app")
        for rules in [[path, code], [code, path]] {
            var engine = try PolicyEngine(policy: Policy(rules: rules, mode: .silentAllow))
            let result = engine.evaluate(precedenceFlow())
            #expect(result.action == .ask)
            #expect(result.selectionStatus == .unresolved)
            #expect(result.unresolvedRuleIDs == ["a-path", "z-code"])
            #expect(result.ruleID == nil)
        }
    }
    @Test("missing signature facts do not fall through to silent allow")
    func missingSignatureFactsDoNotFallThroughToSilentAllow() throws {
        var rule = Rule(id: "trusted", action: .allow)
        rule.process = IdentityPattern(requireTrustedSignature: true)
        var engine = try PolicyEngine(policy: Policy(rules: [rule], mode: .silentAllow))
        let result = engine.evaluate(precedenceFlow())
        #expect(result.action == .ask)
        #expect(result.selectionStatus == .unresolved)
        #expect(result.limitations?.contains(where: { $0.contains("missing") }) == true)
    }
    @Test("a known trusted signature makes the allow an ordinary candidate")
    func aKnownTrustedSignatureMakesTheAllowAnOrdinaryCandidate() throws {
        // Parity row 6: with `signatureTrusted == true` the allow is an ordinary candidate (was: forced Ask).
        var input = precedenceFlow()
        input.process.signatureTrusted = true
        var rule = Rule(id: "trusted", action: .allow)
        rule.process = IdentityPattern(requireTrustedSignature: true)
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        let result = engine.evaluate(input)
        #expect(result.action == .allow)
        #expect(result.ruleID == "trusted")
        #expect(result.alternateRuleIDs == nil)
    }
    @Test("a primary process pattern outranks a helper pattern without guessing its class")
    func aPrimaryProcessPatternOutranksAHelperPatternWithoutGuessingItsClass() throws {
        var primary = Rule(id: "primary", action: .allow)
        primary.process = IdentityPattern(path: "/app")
        var helper = Rule(id: "helper", action: .deny)
        helper.helper = IdentityPattern(path: "/helper")
        var input = precedenceFlow()
        input.helper = ProcessIdentity(path: "/helper")
        var engine = try PolicyEngine(policy: Policy(rules: [helper, primary]))
        #expect(engine.evaluate(input).ruleID == "primary")
    }
    @Test("a canonical IP and a one-address CIDR tie instead of the IP ranking higher")
    func aCanonicalIPAndAOneAddressCIDRTieInsteadOfTheIPRankingHigher() throws {
        let exact = Rule(id: "exact", action: .allow, destination: Destination(.ip, "203.0.113.5"))
        let cidr = Rule(id: "cidr", action: .deny, destination: Destination(.cidr, "203.0.113.5/32"))
        var engine = try PolicyEngine(policy: Policy(rules: [exact, cidr]))
        #expect(engine.evaluate(precedenceFlow()).ruleID == "cidr", "Equal address cardinality reaches the actual action-deny tie breaker")
    }
    @Test("names that disagree go to the operation mode with a warning")
    func namesThatDisagreeGoToTheOperationModeWithAWarning() throws {
        // Parity row 12: one name matches an allow rule, the other matches nothing. The old expectation was an
        // unresolved Ask; the vendor result is "contradictory", which mode handling decides.
        var input = precedenceFlow()
        input.verifiedHostnames?.append("other.example")
        var engine = try PolicyEngine(
            policy: Policy(rules: [Rule(id: "host", action: .allow, destination: Destination(.host, "api.example.com"))], mode: .silentAllow))
        let result = engine.evaluate(input)
        #expect(result.action == .allow)
        #expect(result.selectionStatus == .operationMode)
        #expect(result.warnings == [.contradictoryHostnameResults])
    }
    @Test("unsupported rule shapes are refused before enforcement")
    func unsupportedRuleShapesAreRefusedBeforeEnforcement() throws {
        var bad = Rule(id: "overflow", action: .allow)
        bad.priority = Int.max
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [bad])) }
        bad = Rule(id: "other", action: .allow)
        bad.transport = .other
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [bad])) }
        bad = Rule(id: "empty-pattern", action: .allow)
        bad.process = IdentityPattern()
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [bad])) }
        bad = Rule(id: "block-allow", action: .allow, destination: Destination(.domain, "example.com"))
        bad.groupID = "list"
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [bad], groups: [RuleGroup(id: "list", isBlocklist: true)])) }
        bad.action = .deny
        bad.userID = 501
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [bad], groups: [RuleGroup(id: "list", isBlocklist: true)])) }
    }
}
