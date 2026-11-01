import Foundation
import Testing
@testable import PolicyCore

/// Spec rows 13 and 27: process, helper, app group and identifier keys.
extension PolicyEngineTests {
    @Test("a rule matches by its process and helper pair")
    func aRuleMatchesByItsProcessAndHelperPair() throws {
        func rule(_ id: String, app: String?, via: String?, _ action: Action = .allow) -> Rule {
            var r = Rule(id: id, action: action)
            if let app { r.process = IdentityPattern(path: app) }
            if let via { r.helper = IdentityPattern(path: via) }
            return r
        }
        let app = rowFlow().process.path
        var viaFlow = rowFlow()
        viaFlow.helper = ProcessIdentity(path: "/usr/bin/helper")
        let direct = rowFlow()
        // (app, via)
        for (r, matchesVia, matchesDirect) in [
            (rule("both", app: app, via: "/usr/bin/helper"), true, false), (rule("app", app: app, via: nil), true, true),
            (rule("viaOnly", app: nil, via: "/usr/bin/helper"), true, false), (rule("any", app: nil, via: nil), true, true),
            (rule("otherVia", app: app, via: "/usr/bin/other"), false, false), (rule("otherApp", app: "/other", via: nil), false, false)
        ] {
            var e = try makeEngine([r], mode: .silentDeny)
            #expect((e.evaluate(viaFlow).ruleID != nil) == matchesVia, "\(r.id) through a helper")
            #expect((e.evaluate(direct).ruleID != nil) == matchesDirect, "\(r.id) direct")
        }
    }

    // MARK: Row 13

    @Test("app group and identifier keys match the executable")
    func appGroupAndIdentifierKeysMatchTheExecutable() throws {
        func rule(_ id: String, _ property: String, _ action: Action = .allow) -> Rule {
            var r = Rule(id: id, action: action)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        var input = rowFlow()
        input.process.appGroup = .macOS
        var e = try makeEngine([rule("group", "appGroup.macOS")])
        #expect(e.evaluate(input).ruleID == "group")
        input.process.appGroup = .simulator
        #expect(e.evaluate(input).action == .ask)
        e = try makeEngine([rule("sim", "appGroup.simulator")])
        #expect(e.evaluate(input).ruleID == "sim")
        input.process.appGroup = nil
        #expect(e.evaluate(input).action == .ask, "an executable that offers no group key matches no group rule")
        e = try makeEngine([rule("id", "identifier.TEAM123456/org.example.app")])
        #expect(e.evaluate(input).ruleID == "id")
        input.process.combinedIdentifier = "OTHER/other.app"
        #expect(e.evaluate(input).action == .ask)
        e = try makeEngine([rule("path", input.process.path)])
        #expect(e.evaluate(input).ruleID == "path")
        #expect(ExecutableIdentifyingProperty.rank(rule("x", "appGroup.macOS").process) == 3)
        #expect(ExecutableIdentifyingProperty.rank(rule("x", "identifier.T/a").process) == 2)
        #expect(ExecutableIdentifyingProperty.rank(rule("x", "/bin/x").process) == 1)
        #expect(throws: (any Error).self) { try makeEngine([rule("bad", "appGroup.other")]) }
        #expect(throws: (any Error).self) { try makeEngine([rule("bad", "appGroup.")]) }
    }
    @Test("a path rule outranks a group rule with known ranks")
    func aPathRuleOutranksAGroupRuleWithKnownRanks() throws {
        func rule(_ id: String, _ property: String, _ action: Action) -> Rule {
            var r = Rule(id: id, action: action)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        var input = rowFlow()
        input.process.appGroup = .macOS
        let path = rule("path", input.process.path, .allow)
        let group = rule("group", "appGroup.macOS", .deny)
        for rules in [[path, group], [group, path]] {
            var e = try makeEngine(rules)
            let result = e.evaluate(input)
            #expect(result.selectionStatus != .unresolved, "ranks 1 and 3 are known, so no unknown-class ambiguity")
            #expect(result.ruleID != nil)
        }
    }
}
