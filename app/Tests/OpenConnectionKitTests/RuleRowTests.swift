import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The texts of a row of the rules list, which come from its rule.
struct RuleRowTests {
    private func rule(_ id: String, kind: DestinationKind? = nil) -> Rule { RuleListQueryFakes.rule(id, kind: kind) }

    @Test("the texts of a row come from its rule")
    func textsOfARowComeFromItsRule() {
        var r = rule("a")
        r.priority = 2
        #expect(RuleListQueryFakes.row(r, useCount: 3, approved: false).status == "Unapproved · Priority · Used 3×")
        #expect(RuleListQueryFakes.row(rule("a", kind: .domain)).endpoint == "example.com")
        #expect(RuleListQueryFakes.row(rule("a", kind: .domain)).endpointSymbol == "globe")
        #expect(RuleListQueryFakes.row(rule("a", kind: .host)).endpointSymbol == "server.rack")
        #expect(RuleListQueryFakes.row(rule("a", kind: .cidr)).endpointSymbol == "network")
        #expect(RuleListQueryFakes.row(rule("a")).endpointSymbol == "asterisk")
    }
}
