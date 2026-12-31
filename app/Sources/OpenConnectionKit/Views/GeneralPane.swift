import SwiftUI
import PolicyCore

/// How strict to be, apps that need no question, the menu bar item, shortcuts and updates.
struct GeneralPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Navigator.self) private var navigator
    @Environment(RuleRepository.self) private var repository
    @State private var reviewingApps = false
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.general) {
            VStack(alignment: .leading, spacing: 22) {
                if let problem = repository.lastError { Banner(text: problem, kind: .problem) }
                PresetSection()
                CardSection("Apps You Trust") {
                    CheckBlock(
                        "Allow apps from Apple",
                        detail: """
                            They connect without a question. Tools that run scripts, such as curl and Python, count like any other app. \
                            What you blocked and what is on a blocklist stays blocked.
                            """,
                        isOn: $store.settings.general.allowApplePrograms)
                    ValueRow("Apps you had before OpenConnection") {
                        Button("Allow Apps I Already Have…") { reviewingApps = true }.disabled(store.editingLocked)
                    }
                }
                LoginSection()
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

/// Whether macOS opens the app at login. The switch shows what macOS reports, which the person can also change in System Settings.
private struct LoginSection: View {
    @Environment(ActivationModel.self) private var activation
    /// Nothing is said about a build that cannot be registered before macOS was asked once.
    @State private var asked = false
    var body: some View {
        CardSection("At Login") {
            CheckBlock(
                "Open OpenConnection when you log in",
                detail: "It starts without a window, so it can ask you about new connections. Your rules apply even while it is closed.",
                isOn: Binding(
                    get: { activation.loginStart == .on || activation.loginStart == .awaitingUserApproval },
                    set: { opens in Task { await activation.setOpensAtLogin(opens) } })
            )
            .disabled(activation.loginStart == .unavailable)
            if activation.loginStart == .awaitingUserApproval {
                ValueRow("macOS is not allowing this yet. Turn OpenConnection on in System Settings.") {
                    Button("Open System Settings") { activation.openApprovalSettings() }
                }
            }
            if asked, activation.loginStart == .unavailable {
                Note("This copy of OpenConnection is not signed, so macOS cannot open it at login.")
            }
            if let problem = activation.loginStartProblem { Banner(text: problem, kind: .problem) }
        }
        .task {
            await activation.refreshFromSystem()
            asked = true
        }
        // The person may come back from System Settings, where the answer changes.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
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
                ValueRow("A click on it") {
                    Picker("A click on it", selection: $store.settings.controlCenter.clickSwitchesProtection.moving(.standard)) {
                        Text("Turns protection off and on").tag(true)
                        Text("Opens the panel").tag(false)
                    }.labelsHidden().fixedSize()
                }
                Note(
                    store.settings.controlCenter.clickSwitchesProtection
                        ? "A click with two fingers or the right button opens the panel." : "A click with two fingers or the right button opens a menu.")
                ValueRow("Show") {
                    Picker("Show", selection: $store.settings.controlCenter.contents) {
                        Text("Octopus").tag(MenuBarContents.octopus)
                        Text("Octopus and traffic speed").tag(MenuBarContents.total)
                        Text("Octopus with upload and download").tag(MenuBarContents.bothWays)
                    }.labelsHidden().fixedSize()
                }
                Toggle("Squint when something is blocked", isOn: $store.settings.controlCenter.flashOnBlocked)
                    .help("Blocklists do not count: they block all day.")
                Toggle("Turn red when protection is off", isOn: $store.settings.controlCenter.inactivityWarning)
                Toggle("Show when apps without a rule are allowed or blocked without asking", isOn: $store.settings.controlCenter.silentModeSymbol)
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
