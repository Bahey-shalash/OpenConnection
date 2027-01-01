import AppKit
import Clocks
import PolicyCore
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// A long table makes its rows again and again from the same few while it is scrolled, and still finds each of them.
@MainActor struct TableRowReuseTests {
    private struct Item: Identifiable {
        let id: String
    }
    @Observable final class Wish {
        var row: String?
        init(row: String? = nil) { self.row = row }
    }
    private struct LongTable: View {
        @Bindable var wish: Wish
        let items = (0..<2_000).map { Item(id: "site\($0).example") }
        var body: some View {
            ScrollViewReader { scroll in
                Table(of: Item.self) {
                    TableColumn("Site") { Text(verbatim: $0.id).letsRowsBeReused() }
                } rows: {
                    ForEach(items) { TableRow($0) }
                }
                .modifier(RowJump(target: $wish.row, scroll: scroll, clock: SystemClock()))
            }
        }
    }
    private func shown(_ wish: Wish) throws -> (NSWindow, NSTableView, NSScrollView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LongTable(wish: wish))
        window.layoutIfNeeded()
        let table = try #require(window.contentView.flatMap { Self.table(in: $0) })
        return (window, table, try #require(table.enclosingScrollView))
    }

    @Test("rows that were scrolled out of sight are given back", .timeLimit(.minutes(1)))
    func rowsScrolledOutOfSightAreGivenBack() async throws {
        let (window, table, scroller) = try shown(Wish())
        defer { window.close() }
        for _ in 0..<40 {
            scroller.contentView.scroll(to: NSPoint(x: 0, y: scroller.contentView.bounds.minY + 90))
            scroller.reflectScrolledClipView(scroller.contentView)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            await Task.yield()
        }
        #expect(scroller.contentView.bounds.minY > 3_000, "the table was scrolled")
        #expect(table.subviews.count { $0 is NSTableRowView } < 60, "about 20 rows are in sight")
    }

    @Test("a table opens at the wanted row and goes to each later one, all of it in view", .timeLimit(.minutes(1)))
    func goesToTheWantedRow() async throws {
        let wish = Wish(row: "site1500.example")
        let (window, table, scroller) = try shown(wish)
        defer { window.close() }
        for row in [1_500, 300, 1_999, 10, 1_003] {
            wish.row = "site\(row).example"
            await until("row \(row) is in view") {
                let clip = scroller.contentView
                let top = clip.bounds.minY + clip.contentInsets.top
                let place = table.rect(ofRow: row)
                return wish.row == nil && place.minY >= top - 1 && place.maxY <= clip.bounds.maxY + 1
            }
        }
    }

    /// 595 points is what the list has in a window of the default size with the details open.
    @Test("no column of a blocklist is cut, and the names get the room that is left", arguments: [595.0, 940])
    func theColumnsOfABlocklistFit(width: Double) async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        await graph.store.attach(
            FakeBackend(
                rules: Array(BlocklistParser.rules(for: (0..<30).map { "n\($0).example" }, groupID: "l")), groups: [RuleGroup(id: "l", isBlocklist: true)]))
        let (screen, item) = (graph.rulesScreen, RuleSidebarItem.blocklist("l"))
        let actions = RuleActions(
            screen: screen, repository: graph.store.repository, history: graph.history, item: item, report: { _ in }, ask: { _ in }, showScope: { _ in })
        let rows = screen.ruleRows(item)
        let list = BlocklistTableView(actions: actions, groupID: "l", list: rows, selection: []) { EmptyView() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: list.appParts(graph))
        window.layoutIfNeeded()
        let table = try #require(window.contentView.flatMap { Self.table(in: $0) })
        let room = try #require(table.enclosingScrollView).contentView.bounds.width
        #expect(table.numberOfRows == 30)
        #expect(table.rect(ofColumn: 3).maxX <= room, "the last column ends in sight")
        #expect(table.rect(ofColumn: 3).maxX > room - 40, "no room is left empty")
        #expect(table.tableColumns[1].width > table.tableColumns[2].width, "the names have the most")
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = table(in: child) { return table } }
        return nil
    }
}
