import PolicyCore
import SwiftUI

/// Under the switch while protection is off: when it turns itself on again. One click, and only asked once it matters.
struct PauseChoice: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controls.protection == .off && controls.canSwitch {
                Group {
                    if controls.resumesAt == nil { offers } else { Button("Keep It Off") { controls.pause(nil) } }
                }
                .padding(.top, Theme.Spacing.pt8).transition(.card)
            }
        }
        .controlSize(.small).motion(.standard, value: controls.resumesAt).motion(.standard, value: controls.protection == .off)
    }
    private var offers: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Keep it off").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)  // each button says it
            HStack(spacing: 6) {
                ForEach(ProtectionPause.allCases, id: \.self) { pause in
                    Button {
                        controls.pause(pause)
                    } label: {
                        Text(verbatim: pause.shortTitle).lineLimit(1).frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(Text(verbatim: tr("Keep it off") + " " + pause.title))
                }
            }
            .frame(maxWidth: 330)
        }
    }
}

/// The way back online while the filter keeps everything blocked and the service that could change that does not answer.
struct LetEverythingThroughButton: View {
    @Environment(QuickControls.self) private var controls
    var body: some View {
        Button("Let Everything Through") { Task { await controls.letEverythingThrough() } }
            .help("Turns the filter off, so this Mac is online again without protection")
    }
}

/// The controls of protection as the lines of a menu: in the toolbar of every page and on a right click on the menu bar item.
struct ProtectionMenuItems: View {
    /// In the menu bar at the top of the screen, where the items also have keys.
    var hasKeys = false
    @Environment(QuickControls.self) private var controls
    @Environment(Navigator.self) private var navigator
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        if controls.protection.needsRepair {
            Button(controls.protection.repairTitle) {
                navigator.activator()
                navigator.open(.status())
            }
        }
        if controls.isHeldClosed { LetEverythingThroughButton() }
        // What can do nothing now is left out, except where nothing would be left.
        if controls.canSwitch {
            switches
            Divider()
            choices
        } else if !controls.protection.isBroken {
            Button(controls.filterEnabled ? "Turn Off Protection" : "Turn On Protection") {}.disabled(true)
        }
    }
    /// Far from Command-F, which finds: beside it, a slip turned protection off.
    private static let switchKey = KeyboardShortcut("p", modifiers: [.command, .option])
    @ViewBuilder private var switches: some View {
        @Bindable var controls = controls
        if controls.filterEnabled {
            // Open to see, not in a menu of its own: one move of the hand less.
            Section("Turn Off Protection") {
                ForEach(ProtectionPause.allCases, id: \.self) { pause in Button(pause.title) { controls.pause(pause) } }
                Button("Until I Turn It On") { controls.pause(nil) }.keyboardShortcut(hasKeys ? Self.switchKey : nil)
            }
        } else {
            Button("Turn On Protection") { controls.filterEnabled = true }.keyboardShortcut(hasKeys ? Self.switchKey : nil)
        }
        Divider()
        Toggle("Block Everything", isOn: $controls.blockAllTraffic)
            .keyboardShortcut(hasKeys ? KeyboardShortcut("b", modifiers: [.command, .shift]) : nil)
    }
    @ViewBuilder private var choices: some View {
        @Bindable var controls = controls
        Picker("Apps You Have Not Decided About", selection: $controls.operationMode) {
            ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
        }.pickerStyle(.inline).disabled(!controls.canChooseMode)
        if !repository.profiles.isEmpty {
            Picker("Profile", selection: Binding(get: { repository.activeProfileID }, set: { controls.activateProfile($0) })) {
                Text("No Profile").tag(String?.none)
                ForEach(repository.shownProfiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
            }.pickerStyle(.inline).disabled(!settingsStore.settings.security.allowProfileSwitching)
        }
    }
}
