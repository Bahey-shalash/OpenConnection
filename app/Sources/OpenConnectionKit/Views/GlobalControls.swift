import SwiftUI
import PolicyCore

/// The state of protection in the toolbar of every page, as one button. Its menu holds the controls that Home shows in the open, so a page
/// about something else is not topped by a row of switches. The explanation of the page stands beside its title: at the other end it would move
/// with every button a page adds.
struct GlobalControls: ToolbarContent {
    let page: MainSection
    @Binding var explainsPage: Bool
    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { PageHelpButton(page: page, isShown: $explainsPage) }
        ToolbarItem(placement: .primaryAction) { ProtectionMenu() }
    }
}

private struct ProtectionMenu: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        let blockingAll = controls.showsBlocked
        Menu {
            ProtectionMenuItems()
        } label: {
            Label {
                MorphingText(blockingAll ? tr("Everything Blocked") : controls.protection.title)
            } icon: {
                Image(systemName: blockingAll ? "hand.raised.fill" : controls.protection.symbol)
            }
            .labelStyle(.titleAndIcon).foregroundStyle(blockingAll ? Theme.deny : controls.protection.tint)
        }
        .fixedSize().motion(.word, value: blockingAll ? tr("Everything Blocked") : controls.protection.title)
        // No tooltip: it would lie over the first lines of the menu.
        .accessibilityHint(Text(verbatim: controls.protectionDetail))
    }
}

extension ProtectionState {
    /// The colour of the state. The words beside it say the same.
    var tint: Color {
        switch self {
        case .off, .starting: .secondary
        case .noService, .filterMissing: Theme.deny
        case .notSetUp, .namesUnchecked: Theme.ask
        case .protected: Theme.allow
        }
    }
}

/// The one everyday choice: what happens when an app connects that no rule covers.
struct NewAppsPicker: View {
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    /// The words above the choice instead of beside it.
    var stacked = false
    var body: some View {
        // The panel is too narrow for one line in most languages.
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("Apps you have not decided about").accessibilityHidden(true)  // the choice is called so
                if let profile = repository.profiles.first(where: { $0.id == repository.activeProfileID }) {
                    Text(verbatim: tr("Holds while the profile “%@” is on.", profile.name)).font(.caption).foregroundStyle(.secondary)
                }
                // Otherwise it reads as if Allow let a new app's telemetry through. With protection off it does.
                if controls.listsApply, repository.blocklists.contains(where: \.enabled) {
                    Text("Trackers on your blocklists are always blocked.").font(.caption).foregroundStyle(.secondary)
                }
            }
            SegmentedChoice(
                "Apps you have not decided about", selection: Binding(get: { controls.knownMode }, set: { if let mode = $0 { controls.operationMode = mode } }),
                options: OperationMode.allCases.map { ($0, $0.shortTitle) }
            )
            .fixedSize().disabled(!controls.canChooseMode)
        }
        .help(Text(verbatim: controls.canChooseMode ? controls.knownMode?.promise ?? "" : StoreError.locked.description))
    }
}

/// The active profile. Not shown while there is none to choose.
struct ProfileMenu: View {
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        if !repository.profiles.isEmpty {
            // Whole while there is room. A name longer than that is shortened: it would push the panel wider than it is.
            ViewThatFits(in: .horizontal) {
                picker.fixedSize()
                picker
            }
            .disabled(!settingsStore.settings.security.allowProfileSwitching).help("The profile adds its own rules while it is active")
        }
    }
    private var picker: some View {
        Picker("Profile", selection: Binding(get: { repository.activeProfileID }, set: { controls.activateProfile($0) })) {
            Text("No Profile").tag(String?.none)
            ForEach(repository.shownProfiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
        }
    }
}

/// Refuses every connection at once, the ones that are already open too, and lets them through again.
struct BlockEverythingButton: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        let isOn = controls.blockAllTraffic
        Button {
            controls.blockAllTraffic.toggle()
        } label: {
            Label {
                // As wide as the longer of the two, so the button does not move when the word changes. Both start beside the symbol: from
                // the middle, the shorter one would jump before its letters move.
                ZStack(alignment: .leading) {
                    Text(verbatim: tr("Block Everything")).hidden()
                    Text(verbatim: tr("Unblock Everything")).hidden()
                    // With a colour of its own: on the glass of the menu bar panel, letters drawn in a button without one do not show.
                    MorphingText(isOn ? tr("Unblock Everything") : tr("Block Everything")).foregroundStyle(Color.primary)
                }
            } icon: {
                Image(systemName: isOn ? "play.fill" : "hand.raised.fill").contentTransition(.symbolEffect(.replace))
            }
        }
        .motion(.word, value: isOn)
        .help(
            Text(
                verbatim: isOn ? tr("Let connections through again") : tr("End every connection and block new ones until you turn this off.")))
    }
}

/// A strip across the window, under the toolbar: a symbol, a sentence and one button. It slides in and out, and the page makes room.
private struct WindowStrip: View {
    let symbol: String
    let text: String
    /// Its words, already in the language of the app.
    let button: String
    /// Red for something that keeps the Mac from being online or protected.
    let isAlarm: Bool
    let action: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(isAlarm ? AnyShapeStyle(Theme.deny) : AnyShapeStyle(.secondary)).accessibilityHidden(true)
            Text(verbatim: text).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
            Spacer()
            Button(button, action: action).controlSize(.small).fixedSize().named(button, for: text)
        }
        .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt7)
        .background(isAlarm ? AnyShapeStyle(Theme.deny.opacity(0.14)) : AnyShapeStyle(.quaternary))
        .transition(.strip)
    }
}

/// Says across the window that the filter is switched on but nothing is filtered, with the way to repair it.
struct ProtectionBanner: View {
    @Environment(QuickControls.self) private var controls
    /// The page the button leads to is open. It says itself what is not set up yet, and the button would do nothing.
    let isAtParts: Bool
    let openSetup: () -> Void
    @Environment(HomeModel.self) private var home
    private var isOff: Bool { controls.protection == .off && controls.canSwitch }
    private var isShown: Bool { controls.protection.isAlarm || controls.protection == .notSetUp && !isAtParts || isOff }
    var body: some View {
        VStack(spacing: 0) {
            if isOff {
                // A slip of the hand, or a pause that was forgotten, must be seen on every page.
                WindowStrip(
                    symbol: controls.protection.symbol, text: home.headline + ". " + home.explanation, button: tr("Turn On"), isAlarm: false
                ) { controls.filterEnabled = true }
            } else if isShown {
                WindowStrip(
                    symbol: controls.protection.symbol, text: controls.protectionDetail, button: controls.protection.repairTitle,
                    isAlarm: controls.protection.isAlarm, action: openSetup)
            }
        }
        .clipped().motion(.standard, value: isShown).motion(.standard, value: isOff)
    }
}

/// What became of a link that could not be followed. A link comes from a web page or another app, so silence would look like a broken app.
struct LinkBanner: View {
    @Environment(Navigator.self) private var navigator
    var body: some View {
        VStack(spacing: 0) {
            if let message = navigator.linkMessage {
                WindowStrip(symbol: "link", text: message, button: tr("Dismiss"), isAlarm: false) { navigator.dismissLinkMessage() }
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
                WindowStrip(symbol: "hand.raised.fill", text: tr("Every new connection is blocked"), button: tr("Unblock Everything"), isAlarm: true) {
                    controls.blockAllTraffic = false
                }
            }
        }
        .clipped().motion(.standard, value: controls.everythingBlocked)
    }
}
