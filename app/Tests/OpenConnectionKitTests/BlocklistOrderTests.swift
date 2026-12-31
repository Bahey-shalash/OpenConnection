import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

@MainActor struct BlocklistOrderTests {
    private func row(_ name: String, uses: Int, used: TimeInterval?) -> RuleRow {
        var meta = RuleMetadata(createdAt: Date(timeIntervalSince1970: 0), approved: true)
        meta.useCount = uses
        meta.lastUsedAt = used.map(Date.init(timeIntervalSince1970:))
        return RuleRow(
            rule: domainRule(.deny, name, id: name), meta: meta, active: true, groupName: nil, profileName: nil, now: Date(timeIntervalSince1970: 0))
    }

    @Test("entries sort by the clicked column, both ways, and stay as they are without one")
    func sorts() {
        let list = [row("b.example", uses: 1, used: nil), row("a.example", uses: 5, used: 10), row("c.example", uses: 0, used: 20)]
        func names(_ order: BlocklistOrder) -> [String] { SortedEntries().rows(list, by: order).map(\.id) }
        #expect(names(BlocklistOrder()) == ["b.example", "a.example", "c.example"])
        #expect(names(BlocklistOrder(column: .site)) == ["a.example", "b.example", "c.example"])
        #expect(names(BlocklistOrder(column: .useCount, ascending: false)) == ["a.example", "b.example", "c.example"])
        #expect(names(BlocklistOrder(column: .lastUsed, ascending: false)) == ["c.example", "a.example", "b.example"])
    }

    @Test("the order is kept as text and comes back from the table's columns")
    func isRemembered() {
        for order in [BlocklistOrder(), BlocklistOrder(column: .site), BlocklistOrder(column: .useCount, ascending: false)] {
            #expect(BlocklistOrder(rawValue: order.rawValue) == order)
            #expect(BlocklistOrder(order.comparators) == order)
        }
    }

    @Test("a long list is sorted once, not at every redraw")
    func sortsOnce() {
        let list = [row("b.example", uses: 0, used: nil), row("a.example", uses: 0, used: nil)]
        let sorted = SortedEntries()
        _ = sorted.rows(list, by: BlocklistOrder(column: .site))
        _ = sorted.rows(list, by: BlocklistOrder(column: .site))
        #expect(sorted.timesSorted == 1)
        #expect(sorted.rows(Array(list.dropFirst()), by: BlocklistOrder(column: .site)).map(\.id) == ["a.example"])
        #expect(sorted.timesSorted == 2)
    }
}
