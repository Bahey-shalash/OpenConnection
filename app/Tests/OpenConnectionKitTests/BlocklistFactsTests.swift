import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The facts the blocklist inspector lists: counts of entries, what is off or unapproved, and how often the list was used.
final class BlocklistFactsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func entries(_ count: Int, disabled: Set<Int> = []) -> [Rule] {
        (0..<count).map { i in
            var r = Rule(id: "r\(i)", action: .deny, destination: Destination(.domain, "d\(i).example"))
            if disabled.contains(i) { r.enabled = false }
            return r
        }
    }
    private func rows(
        _ entries: [Rule], meta: GroupMetadata? = nil, builtIn: BuiltInBlocklist? = nil, notLoaded: Int? = nil,
        metadata: @escaping (String) -> RuleMetadata = { _ in RuleMetadata(createdAt: .distantPast) }
    ) -> [String: String] {
        Dictionary(BlocklistFacts.rows(entries: entries, meta: meta, builtIn: builtIn, notLoaded: notLoaded, metadata: metadata).map { ($0.0, $0.1) }) { a, _ in
            a
        }
    }

    func testTheCountsAreEntriesOffAndUnapprovedWithOneAsEntry() {
        let list = entries(5, disabled: [1, 3])
        let facts = rows(list) { id in RuleMetadata(createdAt: .distantPast, approved: id != "r0") }
        XCTAssertEqual(facts["Total"], "5 entries")
        XCTAssertEqual(facts["Disabled"], "2 entries")
        XCTAssertEqual(facts["Unapproved"], "1 entry")
        XCTAssertEqual(rows(entries(1))["Total"], "1 entry")
        XCTAssertEqual(rows([])["Total"], "0 entries")
    }
    func testBigCountsAreGroupedAndAPartialListSaysHowManyAreMissing() {
        XCTAssertEqual(BlocklistFacts.entriesText(12_345), 12_345.formatted() + " entries")
        let facts = rows(entries(3), notLoaded: 7)
        XCTAssertEqual(facts["Total"], "10 entries (not loaded: the service reply was too large)")
    }
    func testUseCountsAddUpAndTheLastUseIsTheLatest() {
        let list = entries(3)
        let facts = rows(list) { id in
            var m = RuleMetadata(createdAt: .distantPast)
            m.useCount = id == "r0" ? 4 : id == "r1" ? 1 : 0
            m.lastUsedAt = id == "r1" ? self.t0 : id == "r0" ? self.t0.addingTimeInterval(-60) : nil
            return m
        }
        XCTAssertEqual(facts["Used"], "5×")
        XCTAssertEqual(facts["Last"], t0.formatted(date: .abbreviated, time: .shortened))
        XCTAssertNil(rows(list)["Last"], "a list never used has no last use")
        XCTAssertEqual(rows(list)["Used"], "0×")
    }
    func testTheAddressTheFileAndTheCheckTimeAppearWhenKnown() {
        var meta = GroupMetadata(name: "Ads", kind: .subscribed, subscriptionURL: "https://example.com/list.txt")
        meta.lastChecked = t0
        let builtIn = BuiltInBlocklist(id: "google", name: "Google Telemetry", summary: "", onByDefault: true)
        let facts = rows(entries(1), meta: meta, builtIn: builtIn)
        XCTAssertEqual(facts["URL"], "https://example.com/list.txt")
        XCTAssertEqual(facts["File"], "blocklists/google.txt")
        XCTAssertEqual(facts["Checked"], t0.formatted(date: .abbreviated, time: .shortened))
        XCTAssertEqual(rows(entries(1))["Checked"], "never")
        XCTAssertNil(rows(entries(1))["URL"])
    }
    func testTheOriginNamesWhereTheListComesFrom() {
        let builtIn = BuiltInBlocklist(id: "apple", name: "Apple Analytics", summary: "", onByDefault: false)
        XCTAssertEqual(BlocklistFacts.originText(builtIn: builtIn, kind: .builtIn), "Built-in list · blocklists/apple.txt")
        XCTAssertEqual(BlocklistFacts.originText(builtIn: nil, kind: .subscribed), "Online list, updates automatically")
        XCTAssertEqual(BlocklistFacts.originText(builtIn: nil, kind: .imported), "Imported list")
        XCTAssertEqual(BlocklistFacts.originText(builtIn: nil, kind: .builtIn), "Built-in list")
        XCTAssertEqual(BlocklistFacts.originText(builtIn: nil, kind: .local), "Your own list")
    }
}
