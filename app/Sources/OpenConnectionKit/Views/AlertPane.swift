import SwiftUI
import PolicyCore

/// The questions about new connections: how an answer starts out, what happens without one, and which notifications come on top.
struct AlertPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(Navigator.self) private var navigator
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.alert) {
            VStack(alignment: .leading, spacing: 22) {
                if repository.mode == .interactive {
                    answerSections
                } else {
                    quietSection.transition(.card)
                }
                NotificationSections()
            }
            .motion(.standard, value: repository.mode)
        }
    }
    /// Without "Ask" nearly nothing is asked, so the choices about questions wait in a fold, with one sentence why.
    private var quietSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardSection("Questions About Apps Without a Rule") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("These only matter while “Apps you have not decided about” is set to Ask.").fixedSize(horizontal: false, vertical: true)
                    Button("Change in General") { navigator.showSettings(.general) }
                }
            }
            DisclosureGroup("Answers and Timing", isExpanded: settingsStore.fold("answers").moving(.standard)) {
                VStack(alignment: .leading, spacing: 22) { answerSections }.padding(.top, Theme.Spacing.pt8)
            }
        }
    }
    @ViewBuilder private var answerSections: some View {
        @Bindable var store = settingsStore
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
        CardSection("Ports and Protocols", help: .addressAndPort) {
            ValueRow("Rules made from a question") {
                Picker("Rules made from a question", selection: $store.settings.alert.portDetail) {
                    ForEach(PortDetail.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
            }
            CheckBlock(
                "Always show the port choices", detail: "Otherwise press D in a question to see them.",
                isOn: $store.settings.alert.alwaysShowPortDetails)
        }
    }
    /// What counts, for a time saved by an earlier version too.
    private var seconds: Int { min(max(settingsStore.settings.alert.timeoutSeconds, AlertCountdown.choices.lowerBound), AlertCountdown.choices.upperBound) }
    private var withoutAnswer: some View {
        @Bindable var store = settingsStore
        return CardSection("Without an Answer") {
            CheckBlock(
                "Answer for me after a while", detail: "Such an answer counts until the app quits. The app then asks again.",
                isOn: $store.settings.alert.timeoutEnabled.moving(.standard))
            if store.settings.alert.timeoutEnabled {
                ValueRow("Then") {
                    Picker("Then", selection: $store.settings.alert.timeoutAction) {
                        Text("Allow").tag(TimeoutAction.allow)
                        Text("Block").tag(TimeoutAction.deny)
                        Text("Close the question").tag(TimeoutAction.cancel)
                    }.labelsHidden().fixedSize().accessibilityLabel("Without an Answer")
                }
                ValueRow("After") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(get: { Double(seconds) }, set: { store.settings.alert.timeoutSeconds = Int($0) }),
                            in: Double(AlertCountdown.choices.lowerBound)...Double(AlertCountdown.choices.upperBound), step: 5
                        ).frame(width: 240).accessibilityLabel(Text("After")).accessibilityValue(Text("\(seconds) seconds"))
                        Text("\(seconds) seconds").monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                Note("macOS holds a connection back for less than half a minute, and some for a few seconds only. Those are answered sooner.")
            }
        }
    }
}
