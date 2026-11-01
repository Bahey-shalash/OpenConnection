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
}
