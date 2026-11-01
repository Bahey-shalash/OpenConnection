import SwiftUI
import PolicyCore
import PolicyWire

struct AlertPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        let timeoutOn = store.settings.alert.timeoutEnabled
        PaneScaffold(.alert) {
            grid {
                SettingsRow(label: "Port and protocol", detail: "Press D in an alert to reveal port and protocol choices.") {
                    Picker("Port and protocol", selection: $store.settings.alert.portDetail) { ForEach(PortDetail.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                }
                CheckRow(title: "Always show port and protocol choices", isOn: $store.settings.alert.alwaysShowPortDetails)
                Divider()
                GridRow {
                    Color.clear
                    Text("Defaults for new alerts").font(.headline)
                }
                SettingsRow(label: "Effective") {
                    Picker("Effective", selection: $store.settings.alert.defaultLifetime) {
                        ForEach(Array(LifetimeOption.settingsGroups.enumerated()), id: \.offset) { index, group in
                            if index > 0 { Divider() }
                            ForEach(group) { Text($0.appTitle).tag($0) }
                        }
                    }.labelsHidden().fixedSize()
                }
                SettingsRow(label: "Affects") {
                    Picker("Affects", selection: $store.settings.alert.defaultScope) { ForEach(AlertScopeKind.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                }
                CheckRow(title: "Limit new rules to the active profile", isOn: $store.settings.alert.restrictToActiveProfile)
                Divider()
                CheckRow(
                    title: "Answer automatically after a delay", detail: "An automatic answer applies to the single connection and saves no rule.",
                    isOn: $store.settings.alert.timeoutEnabled)
                SettingsRow(label: "Then") {
                    Picker("Then", selection: $store.settings.alert.timeoutAction) {
                        Text("Allow").tag(TimeoutAction.allow)
                        Text("Deny").tag(TimeoutAction.deny)
                        Text("Cancel the alert").tag(TimeoutAction.cancel)
                    }
                    .labelsHidden().fixedSize().disabled(!timeoutOn)
                }
                SettingsRow(label: "Delay") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(get: { Double(store.settings.alert.timeoutSeconds) }, set: { store.settings.alert.timeoutSeconds = Int($0) }),
                            in: 5...300, step: 5
                        ).frame(width: 240).accessibilityLabel(Text("Delay"))
                        Text("\(store.settings.alert.timeoutSeconds) seconds").monospacedDigit().foregroundStyle(.secondary)
                    }.disabled(!timeoutOn)
                }
                Divider()
                CheckRow(
                    title: "Confirm with Return and Escape",
                    detail: SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: store.settings.alert.confirmWithReturnAndEscape),
                    isOn: $store.settings.alert.confirmWithReturnAndEscape)
                CheckRow(title: "Warn before denying", isOn: $store.settings.alert.warnOnDeny)
            }
        }
    }
}
