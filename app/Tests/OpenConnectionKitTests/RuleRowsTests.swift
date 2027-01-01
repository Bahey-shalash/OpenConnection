import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The rows of a blocklist, made as they are asked for, against the whole list made at once.
@MainActor struct RuleRowsTests {
    private struct Page {
        let store: RuleStore
        let screen: RulesScreenModel
        let item: RuleSidebarItem
        let ids: [String]

        /// The whole list made at once, as every blocklist was before.
        @MainActor var whole: [RuleRow] { screen.list(item) }
    }
    /// Packed entries, some switched off, some used, some new, and a few rules kept whole.
    private func page() throws -> Page {
        let store = makeStore()
        let names = (0..<600).map { "host\(($0 * 77) % 600).ads\($0 % 7).example.com" }
        let group = try store.importBlocklist(Data((names.joined(separator: "\n") + "\n").utf8), name: "Trackers").group.id
        var noted = domainRule(.deny, "noted.example.net", id: "noted")
        noted.groupID = group
        noted.notes = "kept whole"
        try store.add(noted)
        var other = domainRule(.deny, "aaa.example.net", id: "other")
        other.groupID = group
        other.notes = "also whole"
        try store.add(other)
        let ids = store.rules(inGroup: group).map(\.id)
        try store.repository.setEnabled(false, ruleIDs: [ids[3], ids[40], "noted"])
        for (step, id) in [ids[500], ids[7], ids[7], "other", ids[90]].enumerated() {
            store.recordUse(ruleID: id, at: Date(timeIntervalSince1970: TimeInterval(1_000 + step)))
        }
        for (step, id) in [ids[2], ids[300], "noted"].enumerated() {
            store.repository.ruleMetadata[id] = RuleMetadata(createdAt: Date(timeIntervalSince1970: TimeInterval(step)), approved: false)
        }
        let screen = RulesScreenModel(repository: store.repository, settings: store.settingsStore, currentUserID: 501)
        return Page(store: store, screen: screen, item: .blocklist(group), ids: ids)
    }
    private func facts(_ rows: some Collection<RuleRow>) -> [String] {
        rows.map { "\($0.rule) \($0.meta) \($0.active) \($0.groupName ?? "-") \($0.profileName ?? "-") \($0.endpoint) \($0.expired)" }
    }

    @Test("the lazy rows are the old rows for every search, entry filter, sort and column")
    func sameRows() throws {
        let page = try page()
        #expect(page.store.rules(inGroup: page.store.blocklists[0].id).packedEntry(at: 0) != nil, "the list is packed")
        let searches = [
            "", "  ", "ads3", "HOST7.", "block", "connections to", "under it", "it and", "trackers", "any app", "kept whole", "also", "aaa", "nothing"
        ]
        for search in searches {
            for sort in RuleSort.allCases {
                for entries in EntryFilter.allCases {
                    var query = RuleListQuery(item: page.item)
                    (query.sort, query.entryFilter) = (sort, entries)
                    page.screen.search = search
                    page.screen.setQuery(query, for: page.item)
                    let lazy = page.screen.ruleRows(page.item)
                    #expect(facts(lazy) == facts(page.whole), "\(search) \(sort) \(entries)")
                }
            }
            let count = RuleQuery.count(in: page.store.repository, item: page.item, search: search)
            #expect(count == RuleQuery.rules(in: page.store.repository, item: page.item, search: search).count, "\(search)")
        }
        page.screen.search = ""
        for column in [BlocklistOrder.Column.site, .lastUsed, .useCount] {
            for ascending in [true, false] {
                let order = BlocklistOrder(column: column, ascending: ascending)
                let lazy = SortedEntries().rows(page.screen.ruleRows(page.item), by: order)
                #expect(facts(lazy) == facts(SortedEntries().rows(page.whole, by: order)), "\(order.rawValue)")
                #expect(lazy.places.map(\.id) == lazy.map(\.id))
            }
        }
    }

    @Test("selection, copy, carry and the menu's rows are those of the whole list")
    func sameSelection() throws {
        let page = try page()
        let picked: Set = [page.ids[1], page.ids[555], "noted", "gone"]
        page.screen.select(picked, in: page.item)
        for search in ["", "ads1"] {
            page.screen.search = search
            let (lazy, whole) = (page.screen.ruleRows(page.item), page.whole)
            let selection = page.screen.selection(page.item, rows: lazy)
            #expect(selection == page.screen.selection(page.item, list: whole))
            let rows = lazy.rows(withIDs: selection)
            #expect(facts(rows) == facts(whole.filter { selection.contains($0.id) }))
            #expect(page.screen.copied(selection, list: rows) == page.screen.copied(selection, list: whole))
            if let first = rows.first {
                let (some, all) = (page.screen.carried(first, selection: selection, list: rows), page.screen.carried(first, selection: selection, list: whole))
                #expect(String(describing: some) == String(describing: all))
            }
        }
    }

    @Test("revealing clears what hides an entry, and removing selects the neighbour")
    func revealAndRemove() throws {
        let page = try page()
        page.screen.search = "nothing"
        #expect(page.screen.reveal(page.ids[9], in: page.item) == .cleared)
        #expect(page.screen.reveal("gone", in: page.item) == .elsewhere)
        let shown = page.whole.map(\.id)
        let gone: Set = [shown[4], shown[5]]
        try page.screen.remove(gone, from: page.item)
        #expect(page.screen.selection(page.item, list: page.whole) == [shown[6]])
    }

    @Test("a redraw with an unchanged selection does not walk the list again")
    func selectionIsKept() throws {
        let page = try page()
        let rows = page.screen.ruleRows(page.item)
        page.screen.select([page.ids[1], page.ids[2]], in: page.item)
        #expect(page.screen.selection(page.item, rows: rows) == page.screen.selection(page.item, rows: rows))
        #expect(rows.stamp.listed?.timesWorkedOut == 1)
        page.screen.select([page.ids[3]], in: page.item)
        #expect(page.screen.selection(page.item, rows: rows) == [page.ids[3]])
        #expect(rows.stamp.listed?.timesWorkedOut == 2)
        page.screen.search = "nothing"
        #expect(page.screen.selection(page.item, rows: page.screen.ruleRows(page.item)).isEmpty, "new rows are walked")
    }

    @Test("a redraw with unchanged inputs counts nothing")
    func countsAreKept() throws {
        let page = try page()
        let repository = page.store.repository
        try page.store.add(domainRule(.deny, "one.example.com", id: "one"))
        let counts = KeptCounts()
        func count(_ search: String) -> Int { counts.count(.denied, in: repository, search: search, programs: 0) }
        var worked: Int? { counts.kept[RuleSidebarItem.denied.id]?.timesWorkedOut }
        #expect([count(""), count("")] == [1, 1] && worked == 1)
        #expect([count("two"), count("two")] == [0, 0] && worked == 2)
        try page.store.add(domainRule(.deny, "two.example.com", id: "two"))
        #expect([count("two"), count("two")] == [1, 1] && worked == 3)
    }

    @Test("a redraw with unchanged inputs does no work")
    func redrawDoesNoWork() throws {
        let page = try page()
        let (kept, sorted) = (KeptRows(), SortedEntries())
        let order = BlocklistOrder(column: .site)
        func draw() -> RuleRows { sorted.rows(kept.rows(page.item, of: page.screen), by: order) }
        let first = draw()
        #expect(draw().stamp === first.stamp, "the same list again")
        #expect(kept.kept.timesWorkedOut == 1 && sorted.timesSorted == 1)
        page.screen.search = "ads2"
        #expect(draw().count < first.count)
        #expect(kept.kept.timesWorkedOut == 2 && sorted.timesSorted == 2)
        page.store.recordUse(ruleID: page.ids[11])
        _ = draw()
        #expect(kept.kept.timesWorkedOut == 3, "a use changes what the rows say")
    }
}
