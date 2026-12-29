import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// The rule IDs of online lists, one recipe for every format (`RuleIdentity.listEntry`). The plain list parser is `BlocklistParser` in
/// PolicyCore; it is pinned here beside the Adblock one.
extension AdblockListParserTests {
    /// Pins invariants.md D14 with a literal value, and BUG-SUB-03: a list that changes its format keeps the rules of the names it keeps.
    @Test("a domain has the same rule ID in a plain and in an Adblock list")
    func domainHasTheSameRuleIDInAPlainAndInAnAdblockList() throws {
        let plain = try BlocklistParser.parse(Data("ads.example.com\n0.0.0.0 track.example.net\n".utf8))
        let plainID = try #require(BlocklistParser.rules(from: plain, groupID: "g1").first { $0.destination?.value == "ads.example.com" }?.id)
        #expect(plainID == "b-eu-dL0rphoWZc")
        let adblock = try AdblockListParser.parse(Data("||ads.example.com^\n".utf8))
        #expect(AdblockListParser.rules(from: adblock, groupID: "g1").map(\.id) == [plainID])
    }
}
