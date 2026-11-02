import CryptoKit
import Foundation
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// Generated rule IDs of online lists: `subscription-<64 hex>` over `groupID NUL domain` (plain lists) or `groupID NUL kind NUL value` (the
/// rest). The plain list parser is `BlocklistParser` in PolicyCore; its recipe is pinned here beside the Adblock one it is compared with.
extension AdblockListParserTests {
    private func sha(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Pins invariants.md D14: the plain domain and hosts recipe, with a literal constant.
    @Test("a plain domain list's rule IDs hash the group and the domain")
    func plainDomainListIDs() throws {
        let parsed = try BlocklistParser.parse(Data("ads.example.com\n0.0.0.0 track.example.net\n".utf8))
        let rules = BlocklistParser.rules(from: parsed, groupID: "g1")
        let adsID = try #require(rules.first { $0.destination?.value == "ads.example.com" }?.id)
        #expect(adsID == "subscription-" + sha("g1\0ads.example.com"))
        #expect(adsID == "subscription-da4924dc9582345b1a96c90c43634eca98e4303bce88d3c996c26160feb1dbc3")
    }

    /// Pins invariants.md D14 and BUG-SUB-03: the Adblock recipe adds the kind, so the same domain gets a different ID than in a plain list.
    @Test("an Adblock rule ID differs from the plain list's ID for the same domain")
    func adblockIDsDifferFromPlainListIDsForTheSameDomain() throws {
        let adblock = try AdblockListParser.parse(Data("||ads.example.com^\n".utf8))
        let id = try #require(AdblockListParser.rules(from: adblock, groupID: "g1").first?.id)
        #expect(id == "subscription-" + sha("g1\0domain\0ads.example.com"))
        #expect(id == "subscription-7aef9d2f4ae9868b59973afdb79e12fb6f2f0d262a7c2052e03579c81b5d08e3")
        let plain = "subscription-da4924dc9582345b1a96c90c43634eca98e4303bce88d3c996c26160feb1dbc3"
        #expect(id != plain, "BUG-SUB-03: the two recipes disagree; a fix needs a one-time migration of stored IDs")
    }
}
