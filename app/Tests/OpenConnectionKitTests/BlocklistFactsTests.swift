import PolicyCore
@testable import OpenConnectionKit
import Foundation
import Testing

/// The facts the blocklist inspector lists: counts of entries, what is off or unapproved, and how often the list was used.
struct BlocklistFactsTests {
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
        let known = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, metadata($0.id)) })
        let rows = BlocklistFacts.rows(entries: RuleList(entries), meta: meta, builtIn: builtIn, notLoaded: notLoaded, metadata: known)
        return Dictionary(rows.map { ($0.0, $0.1) }) { a, _ in a }
    }

    @Test("the counts are entries, off and unapproved, with one as an entry")
    func countsAreEntriesOffAndUnapprovedWithOneAsEntry() {
        let list = entries(5, disabled: [1, 3])
        let facts = rows(list) { id in RuleMetadata(createdAt: .distantPast, approved: id != "r0") }
        #expect(facts["Total"] == "5 entries")
        #expect(facts["Disabled"] == "2 entries")
        #expect(facts["New"] == "1 entry")
        #expect(rows(entries(1))["Total"] == "1 entry")
        #expect(rows([])["Total"] == "0 entries")
    }

    @Test("big counts are grouped and a partial list says how many are missing")
    func bigCountsAreGroupedAndAPartialListSaysHowManyAreMissing() {
        #expect(BlocklistFacts.entriesText(12_345) == 12_345.formatted() + " entries")
        let facts = rows(entries(3), notLoaded: 7)
        #expect(facts["Total"] == "10 entries (not loaded)")
    }

    @Test("a list the service left out says when it comes back, not that it is empty")
    func aListLeftOutSaysWhenItComesBack() {
        #expect(BlocklistFacts.sizeText(sites: 29, isPaused: false) == "29 sites")
        #expect(BlocklistFacts.sizeText(sites: 0, isPaused: true) == "Off until you update it or restart the Mac")
        let facts = BlocklistFacts.rows(entries: RuleList([]), meta: nil, builtIn: nil, notLoaded: nil, isPaused: true, metadata: [:])
        #expect(facts.first?.1 == BlocklistFacts.pausedText)
    }

    @Test("the use counts add up and the last use is the latest")
    func useCountsAddUpAndTheLastUseIsTheLatest() {
        let list = entries(3)
        let facts = rows(list) { id in
            var m = RuleMetadata(createdAt: .distantPast)
            m.useCount = id == "r0" ? 4 : id == "r1" ? 1 : 0
            m.lastUsedAt = id == "r1" ? self.t0 : id == "r0" ? self.t0.addingTimeInterval(-60) : nil
            return m
        }
        #expect(facts["Used"] == "5×")
        #expect(facts["Last"] == t0.formatted(date: .abbreviated, time: .shortened))
        #expect(rows(list)["Last"] == nil, "a list never used has no last use")
        #expect(rows(list)["Used"] == "0×")
    }

    @Test("the address, the file and the check time appear when known")
    func addressFileAndCheckTimeAppearWhenKnown() {
        var meta = GroupMetadata(name: "Ads", kind: .subscribed, subscriptionURL: "https://example.com/list.txt")
        meta.lastChecked = t0
        let builtIn = BuiltInBlocklist(id: "google", name: "Google Telemetry", summary: "", onByDefault: true)
        let facts = rows(entries(1), meta: meta, builtIn: builtIn)
        #expect(facts["URL"] == "https://example.com/list.txt")
        #expect(facts["File"] == "blocklists/google.txt")
        #expect(facts["Checked"] == t0.formatted(date: .abbreviated, time: .shortened))
        #expect(rows(entries(1))["Checked"] == "never")
        #expect(rows(entries(1))["URL"] == nil)
    }

    @Test("the origin names where the list comes from")
    func originNamesWhereTheListComesFrom() {
        let builtIn = BuiltInBlocklist(id: "apple", name: "Apple Analytics", summary: "", onByDefault: false)
        #expect(BlocklistFacts.originText(builtIn: builtIn, kind: .builtIn) == "Built-in list · blocklists/apple.txt")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .subscribed) == "Online list, updates automatically")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .imported) == "Imported list")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .builtIn) == "Built-in list")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .local) == "Your own list")
    }
}
