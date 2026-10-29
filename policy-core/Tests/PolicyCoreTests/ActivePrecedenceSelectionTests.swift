import Foundation
import XCTest
@testable import PolicyCore

final class ActivePrecedenceSelectionTests: XCTestCase {
    private struct Corpus: Decodable { let cases: [Case] }
    private struct Case: Decodable {
        let name: String
        let rules: [Rule]
        let groups: [RuleGroup]?
        let expectedRuleID: String
        let expectedAction: Action
    }
    private func flow() -> Flow {
        Flow(
            id: "flow", process: ProcessIdentity(path: "/app", codeIdentifier: "example.app"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["api.example.com"], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
    }
    func testAddressedStaticSelectionCorpusInBothInputOrders() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "precedence-selection-cases", withExtension: "json", subdirectory: "Fixtures"))
        let corpus = try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: url))
        XCTAssertEqual(corpus.cases.count, 12)
        for test in corpus.cases {
            for rules in [test.rules, Array(test.rules.reversed())] {
                var engine = try PolicyEngine(policy: Policy(rules: rules, groups: test.groups ?? []))
                let result = engine.evaluate(flow())
                XCTAssertEqual(result.action, test.expectedAction, test.name)
                XCTAssertEqual(result.ruleID, test.expectedRuleID, test.name)
                XCTAssertEqual(result.selectionStatus, .mappedComparator, test.name)
            }
        }
    }
    func testEqualVerdictDoesNotInventStableIDWinner() throws {
        var a = Rule(id: "a", action: .allow)
        a.hideFromMonitor = true
        let z = Rule(id: "z", action: .allow)
        for rules in [[a, z], [z, a]] {
            var engine = try PolicyEngine(policy: Policy(rules: rules))
            let result = engine.evaluate(flow())
            XCTAssertEqual(result.action, .allow)
            XCTAssertEqual(result.ruleID, rules[0].id, "the first rule in list order is credited, as the vendor did (T1c), not the lower ID")
            XCTAssertEqual(result.selectionStatus, .ambiguousAttribution)
            XCTAssertEqual(result.unresolvedRuleIDs, ["a", "z"])
            // Parity rows 1 and 20: a presentation flag is a separate matcher entry that fires whenever its rule
            // matches, so it no longer depends on winning the filter decision (this expectation was `false` before).
            XCTAssertTrue(result.hideFromMonitor)
            XCTAssertEqual(result.hidingRuleIDs, ["a"])
        }
    }
    func testUnknownExecutablePatternClassDoesNotBecomeCountOrIDTie() throws {
        var path = Rule(id: "a-path", action: .allow)
        path.process = IdentityPattern(path: "/app")
        var code = Rule(id: "z-code", action: .deny)
        code.process = IdentityPattern(codeIdentifier: "example.app")
        for rules in [[path, code], [code, path]] {
            var engine = try PolicyEngine(policy: Policy(rules: rules, mode: .silentAllow))
            let result = engine.evaluate(flow())
            XCTAssertEqual(result.action, .ask)
            XCTAssertEqual(result.selectionStatus, .unresolved)
            XCTAssertEqual(result.unresolvedRuleIDs, ["a-path", "z-code"])
            XCTAssertNil(result.ruleID)
        }
    }
    func testMissingSignatureFactsDoNotFallThroughToSilentAllow() throws {
        var rule = Rule(id: "trusted", action: .allow)
        rule.process = IdentityPattern(requireTrustedSignature: true)
        var engine = try PolicyEngine(policy: Policy(rules: [rule], mode: .silentAllow))
        let result = engine.evaluate(flow())
        XCTAssertEqual(result.action, .ask)
        XCTAssertEqual(result.selectionStatus, .unresolved)
        XCTAssertTrue(result.limitations?.contains(where: { $0.contains("missing") }) == true)
    }
    func testKnownTrustedSignatureIsANormalCandidate() throws {
        // Parity row 6: with `signatureTrusted == true` the allow is an ordinary candidate (was: forced Ask).
        var input = flow()
        input.process.signatureTrusted = true
        var rule = Rule(id: "trusted", action: .allow)
        rule.process = IdentityPattern(requireTrustedSignature: true)
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        let result = engine.evaluate(input)
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.ruleID, "trusted")
        XCTAssertNil(result.alternateRuleIDs)
    }
    func testPrimaryPresenceOutranksHelperPresenceWithoutGuessingPatternClass() throws {
        var primary = Rule(id: "primary", action: .allow)
        primary.process = IdentityPattern(path: "/app")
        var helper = Rule(id: "helper", action: .deny)
        helper.helper = IdentityPattern(path: "/helper")
        var input = flow()
        input.helper = ProcessIdentity(path: "/helper")
        var engine = try PolicyEngine(policy: Policy(rules: [helper, primary]))
        XCTAssertEqual(engine.evaluate(input).ruleID, "primary")
    }
    func testCanonicalIPAndOneAddressCIDRTieRatherThanArtificialExactIPRank() throws {
        let exact = Rule(id: "exact", action: .allow, destination: Destination(.ip, "203.0.113.5"))
        let cidr = Rule(id: "cidr", action: .deny, destination: Destination(.cidr, "203.0.113.5/32"))
        var engine = try PolicyEngine(policy: Policy(rules: [exact, cidr]))
        XCTAssertEqual(engine.evaluate(flow()).ruleID, "cidr", "Equal address cardinality reaches the actual action-deny tie breaker")
    }
    func testNamesThatDisagreeGoToOperationModeWithWarning() throws {
        // Parity row 12: one name matches an allow rule, the other matches nothing. The old expectation was an
        // unresolved Ask; the vendor result is "contradictory", which mode handling decides.
        var input = flow()
        input.verifiedHostnames?.append("other.example")
        var engine = try PolicyEngine(
            policy: Policy(rules: [Rule(id: "host", action: .allow, destination: Destination(.host, "api.example.com"))], mode: .silentAllow))
        let result = engine.evaluate(input)
        XCTAssertEqual(result.action, .allow)
        XCTAssertEqual(result.selectionStatus, .operationMode)
        XCTAssertEqual(result.warnings, [.contradictoryHostnameResults])
    }
    func testUnsupportedRuleShapesRejectedBeforeEnforcement() throws {
        var bad = Rule(id: "overflow", action: .allow)
        bad.priority = Int.max
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [bad])))
        bad = Rule(id: "other", action: .allow)
        bad.transport = .other
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [bad])))
        bad = Rule(id: "empty-pattern", action: .allow)
        bad.process = IdentityPattern()
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [bad])))
        bad = Rule(id: "block-allow", action: .allow, destination: Destination(.domain, "example.com"))
        bad.groupID = "list"
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [bad], groups: [RuleGroup(id: "list", isBlocklist: true)])))
        bad.action = .deny
        bad.userID = 501
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [bad], groups: [RuleGroup(id: "list", isBlocklist: true)])))
    }
}
