import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// A long table makes its rows again and again from the same few while it is scrolled.
@MainActor struct TableRowReuseTests {
    private struct Item: Identifiable {
        let id: Int
    }
    private struct LongTable: View {
        let items = (0..<2_000).map { Item(id: $0) }
        var body: some View {
            Table(of: Item.self) {
                TableColumn("Site") { Text(verbatim: "site\($0.id).example").letsRowsBeReused() }
            } rows: {
                ForEach(items) { TableRow($0) }
            }
        }
    }

    @Test("rows that were scrolled out of sight are given back", .timeLimit(.minutes(1)))
    func rowsScrolledOutOfSightAreGivenBack() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: LongTable())
        window.layoutIfNeeded()
        let table = try #require(window.contentView.flatMap { Self.table(in: $0) })
        let scroller = try #require(table.enclosingScrollView)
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

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = table(in: child) { return table } }
        return nil
    }
}
