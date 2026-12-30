import AppKit
import SwiftUI

/// Scrolls the macOS `Table` it is attached to (as a background) to its last row when `token` changes. `ScrollViewReader`
/// does not drive a `Table`, whose rows are not scroll targets (BUG-ACT-05), so this reaches the table's `NSTableView`.
struct TableScrollAnchor: NSViewRepresentable {
    /// Changing this value scrolls once. The initial value does not.
    var token: Int
    /// For a list with its newest row on top.
    var toFirst = false

    final class Coordinator {
        var token: Int
        init(_ token: Int) { self.token = token }
    }
    func makeCoordinator() -> Coordinator { Coordinator(token) }
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.setAccessibilityElement(false)
        return v
    }
    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.token != token else { return }
        context.coordinator.token = token
        // After SwiftUI has applied the pending update, so the newest row exists.
        DispatchQueue.main.async { [weak view, toFirst] in
            guard let view else { return }
            if toFirst { Self.nearestTable(to: view)?.scrollRowToVisible(0) } else { _ = Self.scrollToLastRow(near: view) }
        }
    }

    /// The table nearest to `view`: the first ancestor whose subtree holds one, searched breadth first.
    static func nearestTable(to view: NSView) -> NSTableView? {
        var ancestor: NSView? = view.superview
        while let current = ancestor {
            var queue = current.subviews.filter { $0 !== view }
            while !queue.isEmpty {
                let next = queue.removeFirst()
                if let table = next as? NSTableView { return table }
                queue.append(contentsOf: next.subviews)
            }
            ancestor = current.superview
        }
        return nil
    }
    /// Brings the last row of the nearest table into view. False when there is no table or it has no rows.
    @discardableResult static func scrollToLastRow(near view: NSView) -> Bool {
        guard let table = nearestTable(to: view), table.numberOfRows > 0 else { return false }
        table.scrollRowToVisible(table.numberOfRows - 1)
        return true
    }
}
