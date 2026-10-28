import AppKit
import XCTest

@testable import OpenConnectionKit

/// BUG-ACT-05: the anchor finds the table it sits beside and scrolls it to the last row.
@MainActor final class TableScrollAnchorTests: XCTestCase {
    private final class Rows: NSObject, NSTableViewDataSource {
        let count: Int
        init(_ count: Int) { self.count = count }
        func numberOfRows(in tableView: NSTableView) -> Int { count }
    }
    private func makeHierarchy(rows: Int) -> (container: NSView, table: NSTableView, anchor: NSView, source: Rows) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let scroll = NSScrollView(frame: container.bounds)
        let table = NSTableView(frame: scroll.bounds)
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c")))
        let source = Rows(rows)
        table.dataSource = source
        scroll.documentView = table
        let anchor = NSView()
        container.addSubview(scroll)
        container.addSubview(anchor)
        table.reloadData()
        scroll.layoutSubtreeIfNeeded()
        return (container, table, anchor, source)
    }
    func testItScrollsTheNeighbouringTableToItsLastRow() throws {
        let h = makeHierarchy(rows: 200)
        let clip = try XCTUnwrap(h.table.enclosingScrollView?.contentView)
        let before = clip.bounds.origin.y
        XCTAssertTrue(TableScrollAnchor.scrollToLastRow(near: h.anchor))
        XCTAssertGreaterThan(clip.bounds.origin.y, before, "the table moved down to the newest row")
        withExtendedLifetime(h.source) {}
    }
    func testItDoesNothingWithoutRowsOrWithoutATable() {
        let empty = makeHierarchy(rows: 0)
        XCTAssertFalse(TableScrollAnchor.scrollToLastRow(near: empty.anchor))
        let lonely = NSView()
        let anchor = NSView()
        lonely.addSubview(anchor)
        XCTAssertFalse(TableScrollAnchor.scrollToLastRow(near: anchor))
    }
}
