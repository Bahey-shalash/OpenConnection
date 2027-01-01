import PolicyCore
import SwiftUI

/// The same controls in the menu bar, so every toolbar command has a menu item.
struct ProtectionCommands: Commands {
    let controls: QuickControls
    let settings: SettingsStore
    let navigator: Navigator
    let repository: RuleRepository
    let mirror: ConfigurationMirror
    var body: some Commands {
        CommandMenu("Protection") {
            ProtectionMenuItems(hasKeys: true).environment(controls).environment(settings).environment(navigator).environment(repository)
            Divider()
            BlockInDNSItem().environment(settings).environment(mirror)
        }
    }
}

/// The switch of the DNS settings in the menu bar. It is off whenever they are.
struct BlockInDNSItem: View {
    @Environment(SettingsStore.self) private var settings
    var body: some View {
        Toggle(LocalizedStringKey(SettingsText.blockInDNS), isOn: Bindable(settings).settings.dns.dnsBlocking).changesSettings()
    }
}

/// File > New Rule and Export History, from any page.
struct NewCommands: Commands {
    let navigator: Navigator
    let settings: SettingsStore
    let sites: DestinationsScreenModel
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Rule…") { navigator.makeRule() }.keyboardShortcut("n", modifiers: .command).disabled(settings.editingLocked)
        }
        CommandGroup(replacing: .importExport) {
            Button("Export History…") {
                navigator.open(.destinations)
                sites.wantsExport = true
            }.disabled(sites.log.records.isEmpty)
        }
    }
}
