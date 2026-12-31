import Foundation
import Testing
@testable import PolicyCore

/// Spec row 13: a rule written for a translocated or temporary path still matches the moved app.
extension PolicyEngineTests {
    @Test("a rule matches a translocated app by its canonical or raw path")
    func ruleMatchesATranslocatedAppByItsCanonicalOrRawPath() throws {
        func rule(_ id: String, _ property: String) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        func flow(_ path: String) -> Flow {
            Flow(
                id: "f", process: ProcessIdentity(path: path), userID: 501, direction: .outgoing, transport: .tcp,
                remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["api.example.com"], timestamp: Date(timeIntervalSince1970: 100))
        }
        let first = "/private/tmp/AppTranslocation/AAAA/d/Foo.app/Contents/MacOS/Foo"
        let moved = "/private/tmp/AppTranslocation/BBBB/d/Foo.app/Contents/MacOS/Foo"
        var engine = try PolicyEngine(policy: Policy(rules: [rule("canonical", "path.private/tmp/*/Foo.app/Contents/MacOS/Foo")]))
        #expect(engine.evaluate(flow(moved)).ruleID == "canonical")
        engine = try PolicyEngine(policy: Policy(rules: [rule("raw", first)]))
        #expect(engine.evaluate(flow(moved)).ruleID == "raw", "a raw rule path is canonicalised the same way")
        #expect(engine.evaluate(flow("/private/tmp/x/Other.app/Contents/MacOS/Other")).action == .ask)
        engine = try PolicyEngine(policy: Policy(rules: [rule("plain", "/Applications/Foo.app/Contents/MacOS/Foo")]))
        #expect(engine.evaluate(flow("/Applications/Foo.app/Contents/MacOS/Foo")).ruleID == "plain")
    }

    private static func translocated(_ digit: String, _ place: String = "Foo.app/Contents/MacOS/Foo") -> String {
        let folder = [8, 4, 4, 4, 12].map { String(repeating: digit, count: $0) }.joined(separator: "-")
        return "/private/var/folders/ab/cd/T/AppTranslocation/\(folder)/d/\(place)"
    }
    /// Whether the only rule decides for the program, and does not leave it to a question.
    private func decides(_ action: Action, _ pattern: IdentityPattern, _ running: ProcessIdentity, asHelper: Bool = false) throws -> Bool {
        var rule = Rule(id: "rule", action: action)
        var flow = flow()
        if asHelper {
            (rule.helper, flow.helper) = (pattern, running)
        } else {
            (rule.process, flow.process) = (pattern, running)
        }
        var engine = try PolicyEngine(policy: Policy(rules: [rule], mode: .interactive))
        let decision = engine.evaluate(flow)
        #expect(decision.action == (decision.ruleID == nil ? .ask : action))
        return decision.ruleID == "rule"
    }

    /// macOS runs a downloaded app that was not moved from another random folder at every start.
    @Test("a block for the path of a translocated app holds at its next start, and for no other program")
    func aBlockForATranslocatedPathHoldsAtTheNextStart() throws {
        let rule = IdentityPattern(path: Self.translocated("1"))
        #expect(try decides(.deny, rule, ProcessIdentity(path: Self.translocated("2"))))
        #expect(try decides(.deny, rule, ProcessIdentity(path: Self.translocated("2"), codeIdentifier: "com.example.foo")))
        #expect(try decides(.allow, rule, ProcessIdentity(path: Self.translocated("1"))), "the folder the rule names needs no proof")
        let next = "22222222-2222-2222-2222-222222222222"
        for other in [
            Self.translocated("2", "Bar.app/Contents/MacOS/Bar"), Self.translocated("2", "x/Foo.app/Contents/MacOS/Foo"),
            "/private/var/folders/ab/cd/T/AppTranslocation/not-a-folder/d/Foo.app/Contents/MacOS/Foo", "/Applications/Foo.app/Contents/MacOS/Foo",
            "/private/tmp/AppTranslocation/\(next)/d/Foo.app/Contents/MacOS/Foo", "/private/var/folders/ab/cd/T/Foo.app/Contents/MacOS/Foo"
        ] { #expect(try !decides(.deny, rule, ProcessIdentity(path: other, codeIdentifier: "com.example.foo")), "\(other)") }
    }

    /// Another app can have the same name and choose the same identifier, so neither says that it is the program that was allowed.
    @Test("an allow for the path of a translocated app follows only the program it was given to", arguments: [false, true])
    func anAllowForATranslocatedPathFollowsOnlyTheSameProgram(asHelper: Bool) throws {
        func running(_ team: String?, trusted: Bool? = nil, stored: CodeRequirementState? = nil, _ identifier: String? = "com.example.foo") -> ProcessIdentity {
            var identity = ProcessIdentity(path: Self.translocated("2"), codeIdentifier: identifier, teamIdentifier: team, signatureTrusted: trusted)
            identity.storedRequirement = stored
            return identity
        }
        let byPath = IdentityPattern(path: Self.translocated("1"))
        let byIdentifier = IdentityPattern(path: byPath.path, codeIdentifier: "com.example.foo")
        let bySigner = IdentityPattern(path: byPath.path, codeIdentifier: "com.example.foo", teamIdentifier: "TEAM123456")
        func follows(_ pattern: IdentityPattern, _ identity: ProcessIdentity) throws -> Bool { try decides(.allow, pattern, identity, asHelper: asHelper) }

        // What a stored requirement confirms is the same program, whatever the rule names.
        for pattern in [byPath, byIdentifier] {
            #expect(try follows(pattern, running(nil, stored: .satisfied)))
            #expect(try !follows(pattern, running(nil)), "anyone can sign with this identifier")
            #expect(try !follows(pattern, running("TEAM123456", trusted: true)), "the rule does not say whose program it is")
            #expect(try !follows(pattern, running("TEAM123456", trusted: true, stored: .unsatisfied)))
        }
        #expect(try !follows(byPath, running(nil, nil)), "unsigned")
        // A rule that names the developer needs a valid signature of that developer.
        #expect(try follows(bySigner, running("TEAM123456", trusted: true)))
        #expect(try !follows(bySigner, running("OTHER12345", trusted: true)))
        #expect(try !follows(bySigner, running("TEAM123456", trusted: true, "com.example.bar")))
        #expect(try !follows(bySigner, running("TEAM123456", trusted: false)))
        #expect(try !follows(bySigner, running("TEAM123456")), "a signature nobody checked proves nothing")
        // A block may be too wide: the worst it does is to stop a program that can be allowed again.
        #expect(try decides(.deny, byPath, running("OTHER12345", trusted: true), asHelper: asHelper))
    }

    /// A lookup does not say whether a stored requirement is met, so it has to leave the answer to the filter.
    @Test("a lookup by an allowed app that macOS moved is not refused before the filter has judged the app")
    func aLookupByAMovedAppIsLeftToTheFilter() throws {
        var allow = Rule(id: "allow", action: .allow, priority: RulePriority.high)
        allow.process = IdentityPattern(path: Self.translocated("1"))
        var deny = Rule(id: "deny", action: .deny)
        deny.destination = Destination(.domain, "example.com")
        let policy = Policy(rules: [allow, deny], mode: .interactive)
        let matcher = try DNSBlockMatcher(policy: policy)
        var flow = flow()
        func refusing(_ process: ProcessIdentity) -> String? {
            matcher.decision(name: "api.example.com", process: process, now: flow.timestamp)?.ruleID
        }
        flow.process = ProcessIdentity(path: Self.translocated("2"), codeIdentifier: "com.example.foo")
        #expect(refusing(flow.process) == nil)
        flow.process.storedRequirement = .satisfied
        var engine = try PolicyEngine(policy: policy)
        #expect(engine.evaluate(flow).ruleID == "allow")
        flow.process.storedRequirement = nil
        #expect(engine.evaluate(flow).ruleID == "deny", "the filter refuses the connection of a program that only looks the same")
        #expect(refusing(ProcessIdentity(path: "/usr/bin/other")) == "deny")
    }

    /// An importer writes the path of a program as its path and as its identifying property.
    @Test("an imported block follows a program to its next folder, an imported allow only a program known to be the same")
    func anImportedRuleFollowsAMovedProgram() throws {
        func matches(_ action: Action, _ written: String, _ running: String, _ identifier: String? = "com.example.foo", _ stored: CodeRequirementState? = nil)
            throws -> Bool
        {
            var identity = ProcessIdentity(path: running, codeIdentifier: identifier)
            identity.storedRequirement = stored
            return try decides(action, LSRulesImporter.pattern(written), identity)
        }
        func brewed(_ version: String, _ tool: String = "wget") -> String { "/opt/homebrew/Cellar/wget/\(version)/bin/\(tool)" }
        #expect(try matches(.deny, Self.translocated("1"), Self.translocated("2")))
        #expect(try matches(.allow, Self.translocated("1"), Self.translocated("2"), "com.example.foo", .satisfied))
        #expect(try matches(.deny, brewed("1.24"), brewed("1.25")))
        #expect(try matches(.allow, brewed("1.24"), brewed("1.24"), nil))
        #expect(try !matches(.allow, Self.translocated("1"), Self.translocated("2")))
        #expect(try !matches(.allow, Self.translocated("1"), Self.translocated("2"), nil))
        #expect(try !matches(.allow, brewed("1.24"), brewed("1.25")), "no stored requirement tells whether it is the same program")
        #expect(try !matches(.allow, "/private/tmp/a/tool", "/private/tmp/b/tool"))
        #expect(try !matches(.deny, brewed("1.24"), brewed("1.25", "other")))
        #expect(try !matches(.deny, "/usr/bin/curl", "/usr/bin/nc"))
    }
}
