import PolicyCore
import PolicyWire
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
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .subscribed) == "Online list", "without the service nothing updates it")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .imported) == "Imported list")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .builtIn) == "Built-in list")
        #expect(BlocklistFacts.originText(builtIn: nil, kind: .local) == "Your own list")
    }

    /// A list set to "Only When I Ask" was said to update automatically.
    @Test("only a list that is on and has a schedule is said to update by itself")
    func onlyAScheduledListUpdatesByItself() {
        func origin(every interval: SubscriptionInterval, active: Bool = true) -> String {
            let descriptor = SubscriptionDescriptor(
                id: "s", url: "https://lists.example.org/ads.txt", kind: .blocklist, groupID: "g", updateIntervalSeconds: interval.rawValue, active: active)
            return BlocklistFacts.originText(builtIn: nil, kind: .subscribed, online: SubscriptionInfo(descriptor: descriptor, phase: .upToDate))
        }
        #expect(origin(every: .weekly) == "Online list, updates automatically")
        #expect(origin(every: .manual) == "Online list")
        #expect(origin(every: .weekly, active: false) == "Online list")
    }

    @Test("a list the service updates shows the service's last look and problem, not an old note of the app's")
    func onlineListShowsWhatTheServiceKnows() {
        var meta = GroupMetadata(name: "Ads", kind: .subscribed, subscriptionURL: "https://lists.example.org/ads.txt")
        (meta.lastChecked, meta.lastError) = (t0, "Update failed: no network.")
        func checked(_ online: SubscriptionInfo?) -> String? {
            let rows = BlocklistFacts.rows(entries: RuleList([]), meta: meta, builtIn: nil, notLoaded: nil, online: online, metadata: [:])
            return rows.first { $0.0 == "Checked" }?.1
        }
        let list = SubscriptionDescriptor(
            id: "s", url: "https://lists.example.org/ads.txt", kind: .blocklist, groupID: "g", updateIntervalSeconds: 86_400, disableNewAllowRules: true,
            active: true)
        let later = t0.addingTimeInterval(5 * 86_400)
        let online = SubscriptionInfo(descriptor: list, phase: .neverUpdated, lastSuccess: later, lastAttempt: later)
        #expect(checked(online) == later.formatted(date: .abbreviated, time: .shortened))
        #expect(BlocklistFacts.problem(meta: meta, online: online) == nil)
        #expect(checked(nil) == t0.formatted(date: .abbreviated, time: .shortened), "without the service the app fetches the list and notes it")
        #expect(BlocklistFacts.problem(meta: meta, online: nil) == "Update failed: no network.")
    }

    @Test("a list with one entry says so in the singular", .shippedCatalogue("de"))
    func oneEntryIsSingular() {
        func text(_ count: Int, enabled: Bool = true) -> String {
            BlocklistFacts.blockingText(entries: RuleList(entries(count)), enabled: enabled, isPaused: false)
        }
        #expect(text(1).hasPrefix("1 Eintrag wird in jedem Profil blockiert"))
        #expect(text(2).hasPrefix("2 Einträge werden in jedem Profil blockiert"))
        #expect(text(2, enabled: false) == "Kein Eintrag dieser Liste wird geprüft.")
    }

    @Test("only entries that are switched on are said to be blocked")
    func entriesSwitchedOffAreNotSaidToBeBlocked() {
        func text(_ count: Int, disabled: Set<Int> = [], notLoaded: Int = 0) -> String {
            BlocklistFacts.blockingText(entries: RuleList(entries(count, disabled: disabled)), notLoaded: notLoaded, enabled: true, isPaused: false)
        }
        #expect(text(5).hasPrefix("5 entries are blocked"))
        #expect(text(5, disabled: [1, 3]).hasPrefix("3 entries are blocked"))
        #expect(text(5, disabled: [1, 3], notLoaded: 7).hasPrefix("10 entries are blocked"), "the service checks what is not loaded here")
        #expect(text(2, disabled: [0, 1]) == "No entry of this list is checked.")
    }
}
