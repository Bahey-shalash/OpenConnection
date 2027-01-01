import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The sidebar in a window as narrow as it may be, which on a 13-inch screen is nearly all there is.
@MainActor struct SidebarRoomTests {
    /// Keeps to its width like a window that fills its screen, and remembers how wide it was asked to be.
    private final class FullWindow: NSWindow {
        var room = CGFloat.infinity
        var widestAsked: CGFloat = 0
        override func setFrame(_ frame: NSRect, display: Bool) {
            widestAsked = max(widestAsked, frame.width)
            super.setFrame(NSRect(x: frame.minX, y: frame.minY, width: min(frame.width, room), height: frame.height), display: display)
        }
    }
    private func splitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView, split.delegate is NSSplitViewController { return split }
        return view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }

    /// On a MacBook Neo only the ends of the sidebar's words were in sight: each time it came back, the content got wider by the sidebar.
    @Test("a sidebar that goes and comes back fast leaves the window and its content as wide as they were")
    func fastSidebarKeepsTheWidth() async throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        let size = NSSize(width: WindowLayout.main, height: 700)
        let window = FullWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = NSHostingController(rootView: MainWindowView(start: .page(.apps)).appParts(graph))
        window.setContentSize(size)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        let split = try #require(window.contentView.flatMap(splitView))
        let controller = try #require(split.delegate as? NSSplitViewController)
        let sidebar = try #require(controller.splitViewItems.first)
        (window.room, window.widestAsked) = (size.width, 0)

        var leftmost: CGFloat = 0
        for pause in [20, 60, 90, 140, 240] {
            controller.toggleSidebar(nil)
            try await Task.sleep(for: .milliseconds(pause))
            controller.toggleSidebar(nil)
            for _ in 0..<25 {
                try await Task.sleep(for: .milliseconds(20))
                leftmost = min(leftmost, split.convert(NSPoint.zero, to: nil).x)
            }
        }
        #expect(!sidebar.isCollapsed)
        #expect(leftmost == 0, "the sidebar's left edge stays in the window")
        #expect(split.frame.width == size.width, "the content is no wider than the window")
        #expect(window.widestAsked <= size.width, "nobody asked for a wider window")
    }
}
