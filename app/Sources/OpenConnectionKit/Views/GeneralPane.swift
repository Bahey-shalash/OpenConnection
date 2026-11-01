import SwiftUI
import PolicyCore
import PolicyWire

struct GeneralPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(QuickControls.self) private var controls
    @Environment(ActivationModel.self) private var activation
    @Environment(Navigator.self) private var navigator
    @Environment(RuleRepository.self) private var repository
    @State private var reviewingApps = false
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.general) {
            grid {
                if let problem = repository.lastError { Banner(text: problem, tint: .red) }
                SettingsRow(
                    label: "Network Filter",
                    detail: controls.filterEnabled
                        ? "Network connections are filtered according to the set of rules." : "No rules are applied while the filter is off."
                ) {
                    OnOffSwitch(title: "Network Filter", isOn: Binding(get: { controls.filterEnabled }, set: { controls.filterEnabled = $0 }))
                }
                SettingsRow(label: "Filter status") {
                    // The filter needs its extension and the policy service; the DNS proxy is separate (names, encrypted DNS).
                    if activation.state(.filterExtension).isActive && activation.state(.policyDaemon).isActive {
                        StatusDot(text: "Running")
                    } else {
                        StatusDot(text: "Not installed or not active", tint: .secondary)
                    }
                }
                SettingsRow(label: "Without a decision", detail: SettingsText.failModeDetail(store.settings.general.filterFailMode)) {
                    Picker("Without a decision", selection: $store.settings.general.filterFailMode) {
                        Text(verbatim: tr("Allow the connection")).tag(FilterFailMode.allow)
                        Text(verbatim: tr("Block only when overloaded")).tag(FilterFailMode.denyOnOverload)
                        Text(verbatim: tr("Block the connection")).tag(FilterFailMode.denyAll)
                    }.labelsHidden().fixedSize()
                }
                Divider()
                SettingsRow(
                    label: "Operation Mode", detail: controls.operationMode.detail + " " + tr("Blocklists stay effective in every mode.")
                ) {
                    HStack(spacing: 8) {
                        VerdictGlyph(action: controls.operationMode.verdict)
                        Picker("Operation Mode", selection: Binding(get: { controls.operationMode }, set: { controls.operationMode = $0 })) {
                            ForEach(OperationMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                }
                Divider()
                CheckRow(
                    title: "Allow Apple programs automatically",
                    detail: "Programs signed by Apple connect without asking when no rule covers them. Deny rules and blocklists still apply.",
                    isOn: $store.settings.general.allowApplePrograms)
                CheckRow(
                    title: "Block All Traffic", detail: "Every new connection is denied until you turn this off. Loopback and OpenConnection keep working.",
                    isOn: Binding(get: { controls.blockAllTraffic }, set: { controls.blockAllTraffic = $0 }))
                SettingsRow(
                    label: "Installed Apps", detail: "Adds an allow rule for each signed app you pick from Applications, so they do not ask one by one."
                ) {
                    Button("Allow Apps Already Installed…") { reviewingApps = true }.disabled(store.editingLocked)
                }
                Divider()
                CheckRow(title: "Show status in menu bar", isOn: $store.settings.general.showMenuBarExtra)
                SettingsRow(label: "Help") {
                    Button("Show Welcome Tour…") {
                        navigator.open(.welcome)
                    }
                }
            }
        }
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
}
