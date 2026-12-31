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

    /// macOS runs a downloaded app that was not moved from another random folder at every start.
    @Test("a rule for the path of a translocated app holds at its next start, and for no other program")
    func aRuleForATranslocatedPathHoldsAtTheNextStart() throws {
        func path(_ folder: String, _ place: String = "Foo.app/Contents/MacOS/Foo") -> String {
            "/private/var/folders/ab/cd/T/AppTranslocation/\(folder)/d/\(place)"
        }
        let (first, next) = ("11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222")
        func decision(_ action: Action, _ running: String, _ identifier: String? = nil) throws -> String? {
            var rule = Rule(id: "rule", action: action)
            rule.process = IdentityPattern(path: path(first))
            var engine = try PolicyEngine(policy: Policy(rules: [rule], mode: .interactive))
            var flow = flow()
            flow.process = ProcessIdentity(path: running, codeIdentifier: identifier)
            return engine.evaluate(flow).ruleID
        }
        #expect(try decision(.deny, path(next)) == "rule")
        #expect(try decision(.allow, path(next), "com.example.foo") == "rule")
        #expect(try decision(.allow, path(first)) == "rule")
        #expect(try decision(.allow, path(next)) == nil, "without a signature nothing says that it is the same program")
        for other in [
            path(next, "Bar.app/Contents/MacOS/Bar"), path(next, "x/Foo.app/Contents/MacOS/Foo"), path("not-a-folder"),
            "/Applications/Foo.app/Contents/MacOS/Foo",
            "/private/tmp/AppTranslocation/\(next)/d/Foo.app/Contents/MacOS/Foo", "/private/var/folders/ab/cd/T/Foo.app/Contents/MacOS/Foo"
        ] { #expect(try decision(.deny, other, "com.example.foo") == nil, "\(other)") }
    }

    /// An importer writes the path of a program as its path and as its identifying property.
    @Test("an imported block follows a program to its next folder, an imported allow only a signed app that macOS moved")
    func anImportedRuleFollowsAMovedProgram() throws {
        func matches(_ action: Action, _ written: String, _ running: String, _ identifier: String? = "com.example.foo") throws -> Bool {
            var rule = Rule(id: "rule", action: action)
            rule.process = LSRulesImporter.pattern(written)
            var engine = try PolicyEngine(policy: Policy(rules: [rule], mode: .interactive))
            var flow = flow()
            flow.process = ProcessIdentity(path: running, codeIdentifier: identifier)
            return engine.evaluate(flow).ruleID == "rule"
        }
        func translocated(_ digit: String) -> String {
            let folder = [8, 4, 4, 4, 12].map { String(repeating: digit, count: $0) }.joined(separator: "-")
            return "/private/var/folders/ab/cd/T/AppTranslocation/\(folder)/d/Foo.app/Contents/MacOS/Foo"
        }
        func brewed(_ version: String, _ tool: String = "wget") -> String { "/opt/homebrew/Cellar/wget/\(version)/bin/\(tool)" }
        #expect(try matches(.deny, translocated("1"), translocated("2")))
        #expect(try matches(.allow, translocated("1"), translocated("2")))
        #expect(try matches(.deny, brewed("1.24"), brewed("1.25")))
        #expect(try matches(.allow, brewed("1.24"), brewed("1.24"), nil))
        #expect(try !matches(.allow, translocated("1"), translocated("2"), nil))
        #expect(try !matches(.allow, brewed("1.24"), brewed("1.25")), "no stored requirement tells whether it is the same program")
        #expect(try !matches(.allow, "/private/tmp/a/tool", "/private/tmp/b/tool"))
        #expect(try !matches(.deny, brewed("1.24"), brewed("1.25", "other")))
        #expect(try !matches(.deny, "/usr/bin/curl", "/usr/bin/nc"))
    }
}
