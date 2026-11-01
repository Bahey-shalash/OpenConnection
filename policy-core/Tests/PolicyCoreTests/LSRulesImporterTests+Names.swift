import Foundation
import Testing
@testable import PolicyCore

/// Internationalised and underscore names in `.lsrules` files (spec row 10).
extension LSRulesImporterTests {
    @Test("the importer accepts internationalised names")
    func theImporterAcceptsInternationalisedNames() throws {
        let rule = try LSRulesFixture.importRule(#""process": "any", "remote-hosts": ["Bücher.example", "a_b.example"], "action": "deny""#)
        #expect(rule.destination?.values == ["a_b.example", "xn--bcher-kva.example"])
        let domains = try LSRulesFixture.importText(#"{"name": "t", "denied-remote-domains": ["münchen.de"]}"#)
        #expect(domains.rules.first?.destination?.value == "xn--mnchen-3ya.de")
        let again = try LSRulesFixture.importText(#"{"name": "t", "denied-remote-domains": ["xn--mnchen-3ya.de"]}"#)
        #expect(again.rules.map(\.id) == domains.rules.map(\.id), "both spellings give the same rule")
        var e = try PolicyEngine(policy: Policy(rules: [rule], groups: [RuleGroup(id: "g")]))
        #expect(e.evaluate(LSRulesFixture.flow(names: ["bücher.example"])).action == .deny)
        let accepted = LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "ünï.example""#))
        #expect(!accepted.contains { $0.path.hasPrefix("rules[0]") })
        #expect(!(LSRulesFixture.issues(LSRulesFixture.file(rule: #""process": "any", "remote-hosts": "a b.example""#)).isEmpty))
    }
}
