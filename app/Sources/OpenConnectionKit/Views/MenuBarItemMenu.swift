import AppKit
import SwiftUI

/// The menu on a right click on the menu bar item, for someone whose plain click opens the panel.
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
