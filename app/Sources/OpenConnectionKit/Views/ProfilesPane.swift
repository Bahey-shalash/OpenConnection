import SwiftUI
import PolicyCore
import PolicyWire

struct ProfilesPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ProfileController.self) private var profiles
    @Environment(RuleRepository.self) private var repository
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var answerProblem: String?
    var body: some View {
        @Bindable var store = settingsStore
        let on = store.settings.profiles.automaticSwitching
        PaneScaffold(.profiles) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Switch with the Network") {
                    VStack(alignment: .leading, spacing: 3) {
                        CheckBlock(
                            "Switch profiles when the network changes",
                            detail: "When this Mac joins a network you linked to a profile, that profile turns on by itself.",
                            isOn: $store.settings.profiles.automaticSwitching)
                        Note(
                            mirror.isRemote
                                ? "macOS tells OpenConnection the name of a Wi-Fi network only if Location Services are on for it."
                                : "Switching works once the background service is connected."
                        ).padding(.leading, Theme.Spacing.pt22)
                    }
                    ValueRow("On a network it does not know") {
                        Picker("On a network it does not know", selection: $store.settings.profiles.unknownNetwork) {
                            Text("Ask").tag(UnknownNetworkAction.ask)
                            Text("Turn the profile off").tag(UnknownNetworkAction.deactivate)
                            Text("Do nothing").tag(UnknownNetworkAction.nothing)
                            Text("Activate a profile").tag(UnknownNetworkAction.activate)
                        }.labelsHidden().fixedSize().disabled(!on)
                    }
                    if store.settings.profiles.unknownNetwork == .activate {
                        ValueRow("Profile") {
                            Picker("Profile", selection: $store.settings.profiles.unknownNetworkProfileID) {
                                Text("None").tag(String?.none)
                                ForEach(repository.profiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                            }.labelsHidden().fixedSize().disabled(!on)
                        }
                    }
                }
                if let q = profiles.networkQuestion {
                    CardSection("Unknown network") {
                        Text(verbatim: SettingsText.unknownNetworkQuestion(ssid: q.wifiSSID))
                        ForEach(repository.profiles, id: \.id) { p in
                            Button("Activate \(p.name) and remember") { answer(profileID: p.id, remember: true) }
                        }
                        Button("Deactivate profile") { answer(profileID: nil, remember: false) }
                        if let answerProblem { Text(verbatim: answerProblem).font(.callout).foregroundStyle(Theme.deny) }
                    }
                }
                CardSection("Right Now") { NetworkStatusSection() }
            }
        }
    }
    /// A refused answer keeps the question open and says why.
    private func answer(profileID: String?, remember: Bool) {
        answerProblem = nil
        do { try profiles.answerNetworkQuestion(profileID: profileID, remember: remember) } catch { answerProblem = String(describing: error) }
    }
}

/// Which profile is on, and the network this Mac is in.
struct NetworkStatusSection: View {
    @Environment(QuickControls.self) private var controls
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(
                "Active profile",
                value: SettingsText.activeProfileLine(name: controls.activeProfileName, source: mirror.status.activeProfileState?.source))
            if mirror.status.activeProfileState?.persisted == false {
                Text("The service could not save the active profile; it applies until the next restart.").font(.caption).foregroundStyle(.orange)
            }
            if let n = mirror.status.networkStatus, let snap = n.snapshot {
                LabeledContent("Network", value: SettingsText.networkLine(snap))
                if let g = snap.gateway { LabeledContent("Gateway", value: g) }
                if let id = n.matchedProfileID { LabeledContent("Its profile", value: repository.profiles.first { $0.id == id }?.name ?? id) }
                if let o = n.outcome { LabeledContent("Last decision", value: SettingsText.networkOutcome(o)) }
                if let at = n.switchedAt { LabeledContent("Switched", value: at.formatted(date: .abbreviated, time: .shortened)) }
            } else if mirror.isRemote {
                Note("No network has been reported yet.")
            }
        }.labeledContentStyle(.valueAtTheEnd)
    }
}
