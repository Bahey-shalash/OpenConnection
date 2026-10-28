import CryptoKit
import PolicyCore
import XCTest

@testable import SubscriptionUpdater

/// Generated rule IDs of online lists: `subscription-<64 hex>` over `groupID NUL domain` (plain lists) or `groupID NUL kind NUL value` (the rest).
final class SubscriptionRuleIDTests: XCTestCase {
    private func sha(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Pins invariants.md D14: the plain domain and hosts recipe, with a literal constant.
    func testPlainDomainListIDs() throws {
        let parsed = try BlocklistParser.parse(Data("ads.example.com\n0.0.0.0 track.example.net\n".utf8))
        let rules = BlocklistParser.rules(from: parsed, groupID: "g1")
        let adsID = try XCTUnwrap(rules.first { $0.destination?.value == "ads.example.com" }?.id)
        XCTAssertEqual(adsID, "subscription-" + sha("g1\0ads.example.com"))
        XCTAssertEqual(adsID, "subscription-da4924dc9582345b1a96c90c43634eca98e4303bce88d3c996c26160feb1dbc3")
    }

    /// Pins invariants.md D14 and BUG-SUB-03: the Adblock recipe adds the kind, so the same domain gets a different ID than in a plain list.
    func testAdblockIDsDifferFromPlainListIDsForTheSameDomain() throws {
        let adblock = try AdblockListParser.parse(Data("||ads.example.com^\n".utf8))
        let id = try XCTUnwrap(AdblockListParser.rules(from: adblock, groupID: "g1").first?.id)
        XCTAssertEqual(id, "subscription-" + sha("g1\0domain\0ads.example.com"))
        XCTAssertEqual(id, "subscription-7aef9d2f4ae9868b59973afdb79e12fb6f2f0d262a7c2052e03579c81b5d08e3")
        let plain = "subscription-da4924dc9582345b1a96c90c43634eca98e4303bce88d3c996c26160feb1dbc3"
        XCTAssertNotEqual(id, plain, "BUG-SUB-03: the two recipes disagree; a fix needs a one-time migration of stored IDs")
    }

    /// Pins invariants.md D14: the address list recipe uses kind `address` for every entry kind.
    func testAddressListIDs() throws {
        let parsed = try AddressListParser.parse(Data("203.0.113.9\n198.51.100.0/24\n".utf8))
        let rules = AddressListParser.rules(from: parsed, groupID: "g1")
        XCTAssertEqual(Set(rules.map(\.id)), ["subscription-" + sha("g1\0address\0203.0.113.9"), "subscription-" + sha("g1\0address\0198.51.100.0/24")])
        XCTAssertTrue(rules.contains { $0.id == "subscription-73ba20363201fb47542686a6475cfac644b2ac23fa98dd72f9cfaf50a1756bf3" })
    }
}
