import AppKit
import SwiftUI

extension View {
    /// Goes on the page beside a sidebar: a sidebar that comes back takes its room from this page. Left to itself macOS (27.3) makes the window
    /// wider by the sidebar whenever SwiftUI brings it back in a window that was resized, which a quick hide and show is enough for. On a small
    /// screen the window can't grow. There the content stayed wider than the window, and only the ends of the sidebar's words were in sight.
    func givesRoomToSidebar() -> some View { background(SidebarRoom().accessibilityHidden(true)) }
}

private struct SidebarRoom: NSViewRepresentable {
    func makeNSView(context: Context) -> SidebarRoomView { SidebarRoomView() }
    func updateNSView(_ view: SidebarRoomView, context: Context) {}
}

/// Says so to the split view it is in. SwiftUI has no word for it, and of AppKit's words only this one leaves the window alone.
private final class SidebarRoomView: NSView {
    private weak var sidebar: NSSplitViewItem?

    /// At every layout, because SwiftUI makes its own choice again after the split view came into the window.
    override func layout() {
        super.layout()
        guard window != nil else { return }
        if sidebar == nil { sidebar = enclosingSidebar() }
        guard let sidebar, sidebar.collapseBehavior != .useConstraints else { return }
        sidebar.collapseBehavior = .useConstraints
    }
    private func enclosingSidebar() -> NSSplitViewItem? {
        var ancestor = superview
        while let view = ancestor, !(view is NSSplitView) { ancestor = view.superview }
        let controller = (ancestor as? NSSplitView)?.delegate as? NSSplitViewController
        return controller?.splitViewItems.first { $0.behavior == .sidebar }
    }
}
