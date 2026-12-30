import Foundation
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
        #expect(RuleListQueryFakes.row(r, useCount: 3, approved: false).status == "New · Priority · Used 3×")
        #expect(RuleListQueryFakes.row(rule("a", kind: .domain)).endpoint == "example.com")
        #expect(RuleListQueryFakes.row(rule("a", kind: .domain)).endpointSymbol == "globe")
        #expect(RuleListQueryFakes.row(rule("a", kind: .host)).endpointSymbol == "server.rack")
        #expect(RuleListQueryFakes.row(rule("a", kind: .cidr)).endpointSymbol == "network")
        #expect(RuleListQueryFakes.row(rule("a")).endpointSymbol == "asterisk")
    }

    @Test("VoiceOver hears of a rule what the eye gets from the pale row, the symbols and the badges")
    func spokenFactsOfARow() {
        var r = rule("a")
        r.userID = RuleListQueryFakes.me
        r.notes = "For work"
        r.enabled = false
        let meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 0))
        let row = RuleRow(rule: r, meta: meta, active: false, groupName: "Office", profileName: "Work", now: Date(timeIntervalSince1970: 0))
        let facts = row.spokenFacts(owner: "Me", showGroup: true)
        #expect(facts.first == "Off")
        #expect(Array(facts.suffix(4)) == ["User: Me", "Profile: Work", "Group: Office", "For work"])
        #expect(!row.spokenFacts(owner: "Me", showGroup: false).contains("Group: Office"), "the list of that very group says it already")
        r.enabled = nil
        let paused = RuleRow(rule: r, meta: meta, active: false, groupName: nil, profileName: nil, now: Date(timeIntervalSince1970: 0))
        #expect(paused.spokenFacts(owner: "Me", showGroup: true).first == "Inactive", "on itself, but its group or the filter is off")
    }
}
