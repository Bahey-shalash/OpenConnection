import AppKit
import SwiftUI

/// The menu of the menu bar item. A click opens the panel, a right click this menu, as it does on other items in the menu bar. A click with
/// Control held down opens the panel too: macOS keeps every left click on the item to itself.
@MainActor final class MenuBarItemMenu {
    private var monitor: Any?

    /// - Parameter closePanel: called first, so that the panel does not stay open behind the menu.
    func start(closePanel: @escaping () -> Void, menu: @escaping () -> some View) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
            guard let button = Self.button(in: event.window?.contentView) else { return event }
            closePanel()
            NSHostingMenu(rootView: menu())
                .popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 4 : -4), in: button)
            return nil
        }
    }
    /// What the item says when the pointer rests on it, and to VoiceOver. SwiftUI keeps both to itself: without this VoiceOver says "Shield", and
    /// nothing at all while the item shows figures.
    static func describe(tip: String, name: String) {
        for window in NSApp.windows {
            guard let button = button(in: window.contentView) else { continue }
            button.toolTip = tip
            // The button drops a name given to itself. Its cell keeps it.
            button.cell?.setAccessibilityLabel(name)
        }
    }
    /// The item's button, which is only in the menu bar's own window.
    private static func button(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        return view as? NSStatusBarButton ?? view.subviews.lazy.compactMap(button(in:)).first
    }
}

struct MenuBarItemMenuContent: View {
    @Environment(HomeModel.self) private var home
    @Environment(Navigator.self) private var navigator
    @Environment(AlertCoordinator.self) private var alerts
    var body: some View {
        Section(home.headline) {
            if !alerts.queue.pending.isEmpty { Button("Answer Now") { open { navigator.open(.alert) } } }
            ProtectionMenuItems()
        }
        Divider()
        Button("Open App") { open { navigator.open(.main) } }
        Button("Settings…") { open { navigator.openSettings() } }
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }
    /// The app is not in front while its menu in the menu bar is used, and its window has to come there.
    private func open(_ window: () -> Void) {
        navigator.activator()
        window()
    }
}
