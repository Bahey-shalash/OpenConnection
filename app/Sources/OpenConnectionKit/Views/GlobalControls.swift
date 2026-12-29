import SwiftUI
import PolicyCore

/// The state of protection in the toolbar of every page, as one button. Its menu holds the controls that Home shows in the open, so a page
/// about something else is not topped by a row of switches.
struct GlobalControls: ToolbarContent {
    var body: some ToolbarContent { ToolbarItem(placement: .primaryAction) { ProtectionMenu() } }
}

private struct ProtectionMenu: View {
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var controls = controls
        let blockingAll = controls.everythingBlocked
        Menu {
            Toggle("Protection", isOn: $controls.filterEnabled)
            Toggle("Block Everything", isOn: $controls.blockAllTraffic)
            Divider()
            Picker("When a New App Connects", selection: $controls.operationMode) {
                ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }.pickerStyle(.inline)
            if !repository.profiles.isEmpty {
                Picker("Profile", selection: Binding(get: { repository.activeProfileID }, set: { controls.activateProfile($0) })) {
                    Text("No Profile").tag(String?.none)
                    ForEach(repository.profiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }.pickerStyle(.inline).disabled(!settingsStore.settings.security.allowProfileSwitching)
            }
        } label: {
            Label {
                Text(verbatim: blockingAll ? tr("Everything Blocked") : controls.protection.title)
            } icon: {
                Image(systemName: blockingAll ? "hand.raised.fill" : controls.protection.symbol)
            }
            .labelStyle(.titleAndIcon).foregroundStyle(blockingAll ? Theme.deny : controls.protection.tint)
        }
        .fixedSize().help(Text(verbatim: controls.protection.detail))
    }
}

extension ProtectionState {
    /// The colour of the state. The words beside it say the same.
    var tint: Color {
        switch self {
        case .off: .secondary
        case .noService, .filterMissing: Theme.deny
        case .namesUnchecked: Theme.ask
        case .protected: Theme.allow
        }
    }
}

/// The one everyday choice: what happens when an app connects that no rule covers.
struct NewAppsPicker: View {
    @Environment(QuickControls.self) private var controls
    /// The words above the choice instead of beside it.
    var stacked = false
    var body: some View {
        @Bindable var controls = controls
        // The panel is too narrow for one line in most languages.
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Text("When a new app connects")
            Picker("When a new app connects", selection: $controls.operationMode) {
                ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .help(Text(verbatim: controls.operationMode.promise))
    }
}

/// The active profile. Not shown while there is none to choose.
struct ProfileMenu: View {
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        if !repository.profiles.isEmpty {
            Picker("Profile", selection: Binding(get: { repository.activeProfileID }, set: { controls.activateProfile($0) })) {
                Text("No Profile").tag(String?.none)
                ForEach(repository.profiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
            }
            .fixedSize().disabled(!settingsStore.settings.security.allowProfileSwitching).help("The profile adds its own rules while it is active")
        }
    }
}

/// Refuses every new connection at once, and lets them through again. The service does not end connections that are already open.
struct BlockEverythingButton: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        Button {
            controls.blockAllTraffic.toggle()
        } label: {
            Label(controls.blockAllTraffic ? tr("Unblock") : tr("Block Everything"), systemImage: controls.blockAllTraffic ? "play.fill" : "hand.raised.fill")
        }
        .help(
            controls.blockAllTraffic
                ? "Let connections through again" : "Block every new connection until you turn this off. Connections that are already open run until they end.")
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
                Button("Fix It…", action: openSetup).controlSize(.small)
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7).background(Theme.deny.opacity(0.14))
        }
    }
}

/// What became of a link that could not be followed. A link comes from a web page or another app, so silence would look like a broken app.
struct LinkBanner: View {
    @Environment(Navigator.self) private var navigator
    var body: some View {
        if let message = navigator.linkMessage {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: message).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
                Spacer()
                Button("Dismiss") { navigator.dismissLinkMessage() }.controlSize(.small)
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7).background(.quaternary)
        }
    }
}

/// Red strip under the toolbar while everything is blocked, so the state is never only a toggle's colour.
struct BlockAllBanner: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        if controls.everythingBlocked {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny)
                Text("Every new connection is blocked").font(.callout.weight(.medium))
                Spacer()
                Button("Unblock") { controls.blockAllTraffic = false }.controlSize(.small)
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7).background(Theme.deny.opacity(0.14))
        }
    }
}
