import PolicyCore
import SwiftUI

/// The same controls in the menu bar, so every toolbar command has a menu item.
public struct ProtectionCommands: Commands {
    @Bindable var controls: QuickControls
    @Bindable var settings: SettingsStore
    public var body: some Commands {
        CommandMenu("Protection") {
            Toggle("Protection", isOn: $controls.filterEnabled).keyboardShortcut("f", modifiers: [.command, .shift])
            Picker("When a New App Connects", selection: $controls.operationMode) {
                ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }
            Divider()
            Toggle("Block Everything", isOn: $controls.blockAllTraffic).keyboardShortcut("b", modifiers: [.command, .shift])
            Toggle("Block Lists by Name", isOn: $settings.settings.dns.dnsBlocking)
        }
    }
}
