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
                    ForEach(repository.shownProfiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                }.pickerStyle(.inline).disabled(!settingsStore.settings.security.allowProfileSwitching)
            }
        } label: {
            Label {
                MorphingText(blockingAll ? tr("Everything Blocked") : controls.protection.title)
            } icon: {
                Image(systemName: blockingAll ? "hand.raised.fill" : controls.protection.symbol)
            }
            .labelStyle(.titleAndIcon).foregroundStyle(blockingAll ? Theme.deny : controls.protection.tint)
        }
        .fixedSize().motion(.word, value: blockingAll ? tr("Everything Blocked") : controls.protection.title)
        .help(Text(verbatim: controls.protection.detail))
    }
}

extension ProtectionState {
    /// The colour of the state. The words beside it say the same.
    var tint: Color {
        switch self {
        case .off, .starting: .secondary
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
            Text("When a new app connects").accessibilityHidden(true)  // the choice is called so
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
                ForEach(repository.shownProfiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
            }
            .fixedSize().disabled(!settingsStore.settings.security.allowProfileSwitching).help("The profile adds its own rules while it is active")
        }
    }
}

/// Refuses every connection at once, the ones that are already open too, and lets them through again.
struct BlockEverythingButton: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        let isOn = controls.blockAllTraffic
        // With protection off nothing would be blocked, so there is nothing to switch on. What is on can still be switched off.
        let isIdle = !controls.filterEnabled && !isOn
        Button {
            controls.blockAllTraffic.toggle()
        } label: {
            Label {
                // As wide as the longer of the two, so the button does not move when the word changes.
                ZStack {
                    Text(verbatim: tr("Block Everything")).hidden()
                    Text(verbatim: tr("Unblock Everything")).hidden()
                    MorphingText(isOn ? tr("Unblock Everything") : tr("Block Everything"))
                }
            } icon: {
                Image(systemName: isOn ? "play.fill" : "hand.raised.fill").contentTransition(.symbolEffect(.replace))
            }
        }
        .motion(.word, value: isOn).disabled(isIdle)
        .help(
            Text(
                verbatim: isIdle
                    ? tr("Protection is off, so nothing would be blocked.")
                    : isOn ? tr("Let connections through again") : tr("End every connection and block new ones until you turn this off.")))
    }
}

/// A strip across the window, under the toolbar: a symbol, a sentence and one button. It slides in and out, and the page makes room.
private struct WindowStrip: View {
    let symbol: String
    let text: String
    let button: LocalizedStringKey
    /// Red for something that keeps the Mac from being online or protected.
    let isAlarm: Bool
    let action: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(isAlarm ? AnyShapeStyle(Theme.deny) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            Text(verbatim: text).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
            Spacer()
            Button(button, action: action).controlSize(.small).fixedSize()
        }
        .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7)
        .background(isAlarm ? AnyShapeStyle(Theme.deny.opacity(0.14)) : AnyShapeStyle(.quaternary))
        .transition(.strip)
    }
}

/// Says across the window that the filter is switched on but nothing is filtered, with the way to repair it.
struct ProtectionBanner: View {
    @Environment(QuickControls.self) private var controls
    let openSetup: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            if controls.protection.isBroken {
                WindowStrip(symbol: controls.protection.symbol, text: controls.protection.detail, button: "Fix It…", isAlarm: true, action: openSetup)
            }
        }
        .clipped().motion(.standard, value: controls.protection.isBroken)
    }
}

/// What became of a link that could not be followed. A link comes from a web page or another app, so silence would look like a broken app.
struct LinkBanner: View {
    @Environment(Navigator.self) private var navigator
    var body: some View {
        VStack(spacing: 0) {
            if let message = navigator.linkMessage {
                WindowStrip(symbol: "link", text: message, button: "Dismiss", isAlarm: false) { navigator.dismissLinkMessage() }
                    .spoken(message)
            }
        }
        .clipped().motion(.standard, value: navigator.linkMessage)
    }
}

/// Red strip under the toolbar while everything is blocked, so the state is never only a toggle's colour.
struct BlockAllBanner: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        VStack(spacing: 0) {
            if controls.everythingBlocked {
                WindowStrip(symbol: "hand.raised.fill", text: tr("Every new connection is blocked"), button: "Unblock Everything", isAlarm: true) {
                    controls.blockAllTraffic = false
                }
            }
        }
        .clipped().motion(.standard, value: controls.everythingBlocked)
    }
}
