import SwiftUI
import PolicyCore

/// Filter switch, mode, profile and Block All, in the toolbar of every section and as menu bar commands.
struct GlobalControls: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) { ProtectionStatusControls() }
        ToolbarItem(placement: .primaryAction) { BlockAllToggle() }
    }
}

/// The filter switch, the mode and the profile, in the middle of the toolbar.
private struct ProtectionStatusControls: View {
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var controls = controls
        HStack(spacing: 10) {
            Toggle(isOn: $controls.filterEnabled) {
                Label {
                    Text(verbatim: controls.protection.title)
                } icon: {
                    Image(systemName: controls.protection.symbol)
                }
                .foregroundStyle(controls.protection.isBroken ? Theme.deny : .primary)
            }
            .toggleStyle(.switch).controlSize(.small).fixedSize()
            .help(Text(verbatim: controls.protection.detail))
            Picker("Connections no rule covers", selection: $controls.operationMode) {
                ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help(Text(verbatim: tr("Connections no rule covers: %@", controls.operationMode.detail)))
            Menu {
                Picker("Profile", selection: Binding(get: { repository.activeProfileID }, set: { controls.activateProfile($0) })) {
                    Text("No Profile").tag(String?.none)
                    ForEach(repository.profiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }.pickerStyle(.inline)
            } label: {
                Label(controls.activeProfileName, systemImage: "person.crop.square")
            }
            .fixedSize().disabled(repository.profiles.isEmpty || !settingsStore.settings.security.allowProfileSwitching)
            .help("Active profile")
        }
    }
}

/// The Block All button at the end of the toolbar.
private struct BlockAllToggle: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        @Bindable var controls = controls
        Toggle(isOn: $controls.blockAllTraffic) { Label("Block All", systemImage: controls.blockAllTraffic ? "xmark.octagon.fill" : "xmark.octagon") }
            .toggleStyle(.button).tint(.red)
            .help(
                controls.blockAllTraffic
                    ? "Every connection is blocked. Click to let connections through again."
                    : "Block every connection until you turn this off. Loopback and OpenConnection keep working.")
    }
}

/// The same controls in the menu bar, so every toolbar command has a menu item.
public struct ProtectionCommands: Commands {
    @Bindable var controls: QuickControls
    @Bindable var settings: SettingsStore
    public var body: some Commands {
        CommandMenu("Protection") {
            Toggle("Network Filter", isOn: $controls.filterEnabled).keyboardShortcut("f", modifiers: [.command, .shift])
            Picker("Connections No Rule Covers", selection: $controls.operationMode) {
                ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }
            Divider()
            Toggle("Block All Traffic", isOn: $controls.blockAllTraffic).keyboardShortcut("b", modifiers: [.command, .shift])
            Toggle("DNS Blocking", isOn: $settings.settings.dns.dnsBlocking)
        }
    }
}

/// Says across the window that the filter is switched on but nothing is filtered, with the way to repair it.
struct ProtectionBanner: View {
    @Environment(QuickControls.self) private var controls
    let openSetup: () -> Void
    var body: some View {
        if controls.protection.isBroken {
            HStack(spacing: 8) {
                Image(systemName: controls.protection.symbol).foregroundStyle(Theme.deny)
                Text(verbatim: controls.protection.detail).font(.callout.weight(.medium))
                Spacer()
                Button("Open Setup", action: openSetup).controlSize(.small)
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7).background(Theme.deny.opacity(0.14))
        }
    }
}

/// Red strip under the toolbar while Block All is on, so the state is never only a toggle's colour.
struct BlockAllBanner: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        if controls.blockAllTraffic {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny)
                Text("Block All is on: every new connection is denied.").font(.callout.weight(.medium))
                Spacer()
                Button("Turn Off") { controls.blockAllTraffic = false }.controlSize(.small)
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7).background(Theme.deny.opacity(0.14))
        }
    }
}
