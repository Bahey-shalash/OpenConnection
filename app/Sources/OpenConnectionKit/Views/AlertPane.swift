import SwiftUI
import PolicyCore

/// The questions about new connections: how an answer starts out, what happens without one, and which notifications come on top.
struct AlertPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.alert) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Your Answer") {
                    ValueRow("Lasts") {
                        Picker("Lasts", selection: $store.settings.alert.defaultLifetime) {
                            ForEach(Array(LifetimeOption.settingsGroups.enumerated()), id: \.offset) { index, group in
                                if index > 0 { Divider() }
                                ForEach(group) { Text($0.appTitle).tag($0) }
                            }
                        }.labelsHidden().fixedSize()
                    }
                    ValueRow("Counts for") {
                        Picker("Counts for", selection: $store.settings.alert.defaultScope) { ForEach(AlertScopeKind.allCases) { Text($0.title).tag($0) } }
                            .labelsHidden().fixedSize()
                    }
                    CheckBlock("Only while the active profile is on", isOn: $store.settings.alert.restrictToActiveProfile)
                    CheckBlock(
                        "Answer with Return and Escape",
                        detail: SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: store.settings.alert.confirmWithReturnAndEscape),
                        isOn: $store.settings.alert.confirmWithReturnAndEscape)
                }
                withoutAnswer
                CardSection("Ports and Protocols") {
                    ValueRow("Rules made from a question") {
                        Picker("Rules made from a question", selection: $store.settings.alert.portDetail) {
                            ForEach(PortDetail.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    CheckBlock(
                        "Always show the port choices", detail: "Otherwise press D in a question to see them.",
                        isOn: $store.settings.alert.alwaysShowPortDetails)
                }
                NotificationSections()
            }
        }
    }
    private var withoutAnswer: some View {
        @Bindable var store = settingsStore
        return CardSection("Without an Answer") {
            CheckBlock(
                "Answer for me after a while", detail: "This counts for the one connection and saves no rule.",
                isOn: $store.settings.alert.timeoutEnabled.moving(.standard))
            if store.settings.alert.timeoutEnabled {
                ValueRow("Then") {
                    Picker("Then", selection: $store.settings.alert.timeoutAction) {
                        Text("Allow").tag(TimeoutAction.allow)
                        Text("Block").tag(TimeoutAction.deny)
                        Text("Close the question").tag(TimeoutAction.cancel)
                    }.labelsHidden().fixedSize()
                }
                ValueRow("After") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(get: { Double(store.settings.alert.timeoutSeconds) }, set: { store.settings.alert.timeoutSeconds = Int($0) }),
                            in: 5...300, step: 5
                        ).frame(width: 240).accessibilityLabel(Text("After"))
                        Text("\(store.settings.alert.timeoutSeconds) seconds").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
