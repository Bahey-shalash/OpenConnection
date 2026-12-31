import PolicyCore
import SwiftUI

/// The same controls in the menu bar, so every toolbar command has a menu item.
struct ProtectionCommands: Commands {
    let controls: QuickControls
    @Bindable var settings: SettingsStore
    let navigator: Navigator
    let repository: RuleRepository
    var body: some Commands {
        CommandMenu("Protection") {
            ProtectionMenuItems(hasKeys: true).environment(controls).environment(settings).environment(navigator).environment(repository)
            Divider()
            Toggle("Block Lists by Name", isOn: $settings.settings.dns.dnsBlocking)
        }
    }
}

/// File > New Rule, from any page.
struct NewCommands: Commands {
    let navigator: Navigator
    let settings: SettingsStore
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Rule…") { navigator.makeRule() }.keyboardShortcut("n", modifiers: .command).disabled(settings.editingLocked)
        }
    }
}
