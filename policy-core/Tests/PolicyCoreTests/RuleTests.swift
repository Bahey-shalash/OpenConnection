import Foundation
import Testing

@testable import PolicyCore

/// The layout of `Rule`: a blocklist holds one per name, so what an entry does not use must cost nothing.
struct RuleTests {
    @Test("a blocklist entry is small and stores no details, also after they were read or cleared")
    func aListEntryIsSmall() {
        #expect(MemoryLayout<Rule>.stride <= 96)
        var rule = Rule(id: "a", action: .deny, destination: Destination(.domain, "ads.example"))
        #expect(rule.process == nil && rule.lifetime == nil)
        rule.process = nil
        rule.notes = nil
        #expect(!rule.hasDetails)
    }

    @Test("a copy keeps its own details")
    func aCopyKeepsItsOwnDetails() {
        var rule = Rule(id: "a", action: .deny)
        rule.process = IdentityPattern(path: "/usr/bin/curl")
        var copy = rule
        copy.process?.path = "/usr/bin/wget"
        copy.notes = "mine"
        #expect(rule.process?.path == "/usr/bin/curl" && rule.notes == nil)
        #expect(copy.process?.path == "/usr/bin/wget" && copy.notes == "mine")
    }

    @Test("a decoded rule has details only when its object names one")
    func aDecodedRuleHasDetailsOnlyWhenNamed() throws {
        let plain = try JSONDecoder().decode(Rule.self, from: Data(#"{"id":"a","action":"deny","priority":0,"unknown":1}"#.utf8))
        #expect(!plain.hasDetails)
        let full = try JSONDecoder().decode(Rule.self, from: Data(#"{"id":"a","action":"deny","userID":501}"#.utf8))
        #expect(full.userID == 501)
    }
}
