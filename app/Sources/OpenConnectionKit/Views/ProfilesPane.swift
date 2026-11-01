import SwiftUI
import PolicyCore
import PolicyWire

struct ProfilesPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ProfileController.self) private var profiles
    @Environment(RuleRepository.self) private var repository
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var store = settingsStore
        let on = store.settings.profiles.automaticSwitching
        PaneScaffold(.profiles) {
            VStack(alignment: .leading, spacing: 24) {
                grid {
                    CheckRow(
                        title: "Switch profiles when the network changes",
                        detail: "When joining a known network, its associated profile is activated automatically.",
                        isOn: $store.settings.profiles.automaticSwitching)
                    SettingsRow(label: "When joining an unknown network") {
                        Picker("When joining an unknown network", selection: $store.settings.profiles.unknownNetwork) {
                            Text("Ask").tag(UnknownNetworkAction.ask)
                            Text("Deactivate the active profile").tag(UnknownNetworkAction.deactivate)
                            Text("Do nothing").tag(UnknownNetworkAction.nothing)
                            Text("Activate a profile").tag(UnknownNetworkAction.activate)
                        }.labelsHidden().fixedSize().disabled(!on)
                    }
                    if store.settings.profiles.unknownNetwork == .activate {
                        SettingsRow(label: "Profile") {
                            Picker("Profile", selection: $store.settings.profiles.unknownNetworkProfileID) {
                                Text("None").tag(String?.none)
                                ForEach(repository.profiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                            }.labelsHidden().fixedSize().disabled(!on)
                        }
                    }
                    CheckRow(
                        title: "Save geolocations of networks",
                        detail: "Remembers where a network was, for the map.",
                        isOn: $store.settings.profiles.saveGeolocations)
                    CheckRow(
                        title: "Distinguish OpenVPN remote servers",
                        detail:
                            "When on, the app tries to detect the hostname of an OpenVPN remote, so each remote can have its own profile. When "
                            + "off, all OpenVPN remotes count as one network.",
                        isOn: $store.settings.profiles.distinguishOpenVPNRemotes)
                    IndentRow {
                        Note(
                            mirror.isRemote
                                ? "Wi-Fi names need Location Services. The service switches profiles when its network discovery reports a change."
                                : "Not connected to the service: switching happens only when a network adapter reports a change.")
                    }
                }
                if let q = profiles.networkQuestion {
                    CardSection("Unknown network") {
                        Text(verbatim: SettingsText.unknownNetworkQuestion(ssid: q.wifiSSID))
                        ForEach(repository.profiles, id: \.id) { p in
                            Button("Activate \(p.name) and remember") { try? profiles.answerNetworkQuestion(profileID: p.id, remember: true) }
                        }
                        Button("Deactivate profile") { try? profiles.answerNetworkQuestion(profileID: nil, remember: false) }
                    }
                }
                CardSection("Network") { NetworkStatusSection() }
                CardSection("Profiles") {
                    if repository.profiles.isEmpty { Note("No profiles yet. Create one with Add in the rules window.") }
                    ForEach(repository.profiles, id: \.id) { p in
                        LabeledContent(p.name, value: SettingsText.profileSummary(networks: p.networks.count, mode: p.mode.title))
                    }
                }
            }
        }
    }
}

struct NetworkStatusSection: View {
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    var body: some View {
        let s = settingsStore.settings.profiles
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Automatic switching", value: tr(s.automaticSwitching ? "On" : "Off"))
            if let n = mirror.status.networkStatus, let snap = n.snapshot {
                LabeledContent(
                    "Network",
                    value: SettingsText.networkLine(snap))
                if let g = snap.gateway { LabeledContent("Gateway", value: g) }
                if let id = n.matchedProfileID { LabeledContent("Matched profile", value: repository.profiles.first { $0.id == id }?.name ?? id) }
                if let o = n.outcome { LabeledContent("Last decision", value: SettingsText.networkOutcome(o)) }
                if let at = n.switchedAt { LabeledContent("Switched", value: at.formatted(date: .abbreviated, time: .shortened)) }
            } else {
                Note(mirror.isRemote ? "The service has not reported a network yet." : "Network status comes from the policy service.")
            }
            LabeledContent(
                "Active profile",
                value: SettingsText.activeProfileLine(name: controls.activeProfileName, source: mirror.status.activeProfileState?.source))
            if mirror.status.activeProfileState?.persisted == false {
                Text("The service could not save the active profile; it applies until the next restart.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
