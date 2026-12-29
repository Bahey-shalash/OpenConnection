import SwiftUI
import PolicyCore

/// Apps that need no question, the menu bar item, shortcuts and updates.
struct GeneralPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Navigator.self) private var navigator
    @Environment(RuleRepository.self) private var repository
    @State private var reviewingApps = false
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.general) {
            VStack(alignment: .leading, spacing: 22) {
                if let problem = repository.lastError { Banner(text: problem, tint: .red) }
                CardSection("Apps You Trust") {
                    CheckBlock(
                        "Allow apps from Apple",
                        detail: "They connect without a question. What you blocked and what is on a blocklist stays blocked.",
                        isOn: $store.settings.general.allowApplePrograms)
                    ValueRow("Apps you had before OpenConnection") {
                        Button("Allow Apps I Already Have…") { reviewingApps = true }.disabled(store.editingLocked)
                    }
                }
                MenuBarSection()
                CardSection("Shortcuts") { ShortcutRows() }
                UpdateSections()
                CardSection("Help") {
                    ValueRow("The first steps") { Button("Show Welcome Again…") { navigator.open(.welcome) } }
                }
            }
        }
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
}

/// What the menu bar item shows.
private struct MenuBarSection: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        let shown = store.settings.general.showMenuBarExtra
        CardSection("Menu Bar") {
            CheckBlock("Show OpenConnection in the menu bar", isOn: $store.settings.general.showMenuBarExtra)
            VStack(alignment: .leading, spacing: 8) {
                ValueRow("Show as") {
                    Picker("Show as", selection: $store.settings.controlCenter.menuBarStyle) {
                        Text("Shield").tag(MenuBarStyle.symbol)
                        Text("Traffic speed").tag(MenuBarStyle.rates)
                    }.labelsHidden().fixedSize()
                }
                if store.settings.controlCenter.menuBarStyle == .symbol {
                    Toggle("Show the traffic speed beside it", isOn: $store.settings.controlCenter.numericRates)
                }
                Toggle("Flash when something is blocked", isOn: $store.settings.controlCenter.flashOnBlocked)
                Toggle("Warn when protection is off", isOn: $store.settings.controlCenter.inactivityWarning)
                Toggle("Show when new apps are allowed or blocked without asking", isOn: $store.settings.controlCenter.silentModeSymbol)
            }
            .toggleStyle(.checkbox).disabled(!shown)
            ValueRow("Speed in") {
                Picker("Speed in", selection: $store.settings.controlCenter.rateUnit) {
                    Text("Bytes per second").tag(RateUnit.bytes)
                    Text("Bits per second").tag(RateUnit.bits)
                }.labelsHidden().fixedSize()
            }
        }
    }
}
