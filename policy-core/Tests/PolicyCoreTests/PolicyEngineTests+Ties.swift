import Foundation
import Testing
@testable import PolicyCore

/// Two rules that are equal but for how they recognise the program: by its path, or by who signed it (invariants F39). A silent mode never asks because
/// of them, and a verified developer is more specific than a path.
extension PolicyEngineTests {
    private static let silentModes = [OperationMode.silentAllow, .silentDeny]
    private func byPath(_ action: Action) -> Rule {
        var rule = Rule(id: "path", action: action)
        rule.process = IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example")
        return rule
    }
    /// An identifier alone, which anyone can sign a program with.
    private func byIdentifier(_ action: Action) -> Rule {
        var rule = Rule(id: "identifier", action: action)
        rule.process = IdentityPattern(codeIdentifier: "org.example.app")
        return rule
    }
    private func byDeveloper(_ action: Action) -> Rule {
        var rule = Rule(id: "developer", action: action)
        rule.process = IdentityPattern(codeIdentifier: "org.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
        return rule
    }
    private func byAnyTrustedSignature(_ action: Action) -> Rule {
        var rule = Rule(id: "any trusted", action: action)
        rule.process = IdentityPattern(requireTrustedSignature: true)
        return rule
    }
    private func decision(_ rules: [Rule], _ mode: OperationMode, _ flow: Flow? = nil) throws -> Decision {
        var engine = try makeEngine(rules, mode: mode)
        let result = engine.evaluate(flow ?? rowFlow())
        var reversed = try makeEngine(rules.reversed(), mode: mode)
        #expect(reversed.evaluate(flow ?? rowFlow()).action == result.action, "the order of the rules decides nothing")
        return result
    }

    @Test("a tie in a silent mode goes to the refusing rule", arguments: silentModes)
    func aTieInASilentModeGoesToTheRefusingRule(mode: OperationMode) throws {
        for (rules, refusing) in [([byPath(.allow), byIdentifier(.deny)], "identifier"), ([byPath(.deny), byIdentifier(.allow)], "path")] {
            let result = try decision(rules, mode)
            #expect(result.action == .deny)
            #expect(result.ruleID == refusing)
        }
        #expect(try decision([byPath(.ask), byIdentifier(.deny)], mode).action == .deny)
    }
    @Test("a tie between Allow and Ask, or two Asks, follows a silent mode", arguments: silentModes)
    func aTieBetweenAllowAndAskFollowsASilentMode(mode: OperationMode) throws {
        let expected: Action = mode == .silentAllow ? .allow : .deny
        #expect(try decision([byPath(.allow), byIdentifier(.ask)], mode).action == expected)
        #expect(try decision([byPath(.ask), byIdentifier(.ask)], mode).action == expected)
    }
    @Test("a verdict tied rules share holds in a silent mode, a once-rule among them included", arguments: silentModes)
    func aVerdictTiedRulesShareHoldsInASilentMode(mode: OperationMode) throws {
        var once = byIdentifier(.allow)
        once.lifetime = Lifetime(.once)
        #expect(try decision([byPath(.allow), byIdentifier(.allow)], mode).action == .allow)
        #expect(try decision([byPath(.allow), once], mode).action == .allow)
        #expect(try decision([byPath(.allow), once], .interactive).action == .ask)
    }
    @Test("a tie is still asked about when a person is there to answer")
    func aTieIsStillAskedAboutWhenAPersonIsThereToAnswer() throws {
        for rules in [[byPath(.allow), byIdentifier(.deny)], [byPath(.deny), byIdentifier(.allow)], [byPath(.allow), byIdentifier(.ask)]] {
            let result = try decision(rules, .interactive)
            #expect(result.action == .ask)
            #expect(result.selectionStatus == .unresolved)
            #expect(result.unresolvedRuleIDs == ["identifier", "path"])
        }
    }
    @Test("a rule for a verified developer ranks above one for a path", arguments: OperationMode.allCases)
    func aRuleForAVerifiedDeveloperRanksAboveOneForAPath(mode: OperationMode) throws {
        for (developer, path) in [(Action.allow, Action.deny), (.deny, .allow)] {
            let result = try decision([byDeveloper(developer), byPath(path)], mode)
            #expect(result.action == developer)
            #expect(result.ruleID == "developer")
            #expect(result.selectionStatus == .mappedComparator)
        }
        // Another program at the same place is not the developer's.
        var replaced = rowFlow()
        replaced.process.signatureTrusted = false
        replaced.process.teamIdentifier = nil
        #expect(try decision([byDeveloper(.allow), byPath(.deny)], mode, replaced).action == .deny)
    }
    @Test("a rule for one program ranks above one for any trusted app", arguments: OperationMode.allCases)
    func aRuleForOneProgramRanksAboveOneForAnyTrustedApp(mode: OperationMode) throws {
        var imported = byPath(.deny)
        imported.process?.identifyingProperty = rowFlow().process.path
        for program in [byPath(.deny), byIdentifier(.deny), byDeveloper(.deny), imported] {
            for (own, other) in [(Action.allow, Action.deny), (.deny, .allow)] {
                var program = program
                program.action = own
                let result = try decision([program, byAnyTrustedSignature(other)], mode)
                #expect(result.action == own)
                #expect(result.ruleID == program.id)
            }
        }
        // Any other trusted app goes by the general rule, which still counts for more than one without any app.
        var other = rowFlow()
        other.process = ProcessIdentity(path: "/usr/bin/curl", signatureTrusted: true)
        #expect(try decision([byPath(.deny), byAnyTrustedSignature(.allow)], mode, other).action == .allow)
        #expect(try decision([Rule(id: "all", action: .deny), byAnyTrustedSignature(.allow)], mode).action == .allow)
    }
    @Test("a rule about one helper is never outranked by how a wider rule recognises the program")
    func aRuleAboutOneHelperIsNeverOutrankedByAWiderRule() throws {
        var helper = byPath(.deny)
        helper.helper = IdentityPattern(path: "/usr/bin/curl")
        var flow = rowFlow()
        flow.helper = ProcessIdentity(path: "/usr/bin/curl")
        #expect(try decision([byDeveloper(.allow), helper], .interactive, flow).action == .ask)
        #expect(try decision([byDeveloper(.allow), helper], .silentAllow, flow).action == .deny)
        var anyTrusted = byAnyTrustedSignature(.deny)
        anyTrusted.helper = helper.helper
        #expect(try decision([byPath(.allow), anyTrusted], .interactive, flow).action == .ask)
        #expect(try decision([byPath(.allow), anyTrusted], .silentAllow, flow).action == .deny)
    }
}
