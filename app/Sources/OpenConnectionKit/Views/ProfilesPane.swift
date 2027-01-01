import SwiftUI
import PolicyCore
import PolicyWire

struct ProfilesPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(NetworkFollower.self) private var network
    @Environment(RuleRepository.self) private var repository
    @Environment(ConfigurationMirror.self) private var mirror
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
                        Picker("On a network it does not know", selection: $store.settings.profiles.unknownNetwork.moving(.standard)) {
                            Text("Ask").tag(UnknownNetworkAction.ask)
                            Text("Turn the Profile Off").tag(UnknownNetworkAction.deactivate)
                            Text("Do Nothing").tag(UnknownNetworkAction.nothing)
                            Text("Turn a Profile On").tag(UnknownNetworkAction.activate)
                        }.labelsHidden().fixedSize().disabled(!on)
                    }
                    if store.settings.profiles.unknownNetwork == .activate {
                        ValueRow("Profile") {
                            Picker(
                                "Profile",
                                selection: Binding(
                                    get: { store.settings.profiles.profileForUnknownNetworks(among: repository.shownProfiles) },
                                    set: { store.settings.profiles.unknownNetworkProfileID = $0 })
                            ) {
                                Text("None").tag(String?.none)
                                ForEach(repository.shownProfiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                            }.fitsItsRow().labelsHidden().disabled(!on)
                        }
                    }
                }
                if let question = network.question { NetworkQuestionSection(name: SettingsText.networkTitle(question)) }
                RememberedNetworksSection()
                FocusSection()
                CardSection("Right Now") { NetworkStatusSection() }
            }
            .motion(.standard, value: network.question != nil)
            .motion(.standard, value: store.settings.profiles.rememberedNetworks)
        }
    }
}

/// What a Focus can do here and where that is set up. macOS keeps the choice, so there is nothing to set on this page.
private struct FocusSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(\.openURL) private var openURL
    var body: some View {
        CardSection("Focus") {
            VStack(alignment: .leading, spacing: 3) {
                Text("A Focus can turn on a profile and let questions wait until it ends.").fixedSize(horizontal: false, vertical: true)
                Note(
                    """
                    Choose a Focus in System Settings, then Add Filter and OpenConnection. While questions wait, the connections are blocked. Afterwards \
                    you see the questions in one list. Your rules and lists apply all the time.
                    """)
                Note("macOS opens OpenConnection when your Focus changes. Until then, what the last Focus asked for stays in force.")
            }
            if let line = mirror.status.focus.flatMap({ focus in
                SettingsText.focusLine(focus.choice) { id in repository.profiles.first { $0.id == id }?.name }
            }) {
                LabeledContent("On now", value: line).labeledContentStyle(.valueAtTheEnd)
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") {
                Button("Open Focus Settings…") { openURL(url) }
            }
        }
    }
}

/// The question of the alert window about a network nobody has decided on yet.
private struct NetworkQuestionSection: View {
    @Environment(NetworkFollower.self) private var network
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @State private var problem: String?
    let name: String
    var body: some View {
        CardSection("A Network It Does Not Know") {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name)
                Text(verbatim: network.questionText).fixedSize(horizontal: false, vertical: true)
            }
            Button("Do Nothing") { network.doNothing() }
            Button("Turn the Profile Off") { answer { try network.turnProfileOff() } }
            ForEach(repository.shownProfiles, id: \.id) { p in
                Button("Turn On “\(p.name)”") { answer { try network.turnOn(profileID: p.id) } }
            }
            if let problem { ProblemText(problem) }
        }
    }
    /// A refused answer keeps the question open and says why.
    private func answer(_ change: () throws -> Void) {
        problem = nil
        do { try history.perform(tr("Remember Network"), change) } catch { problem = errorText(error) }
    }
}

/// The networks answered with "Do Nothing" or "Turn the Profile Off", each with a button that takes the answer back.
private struct RememberedNetworksSection: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    var body: some View {
        let entries = settingsStore.settings.profiles.rememberedNetworks.entries
        if !entries.isEmpty {
            CardSection("Remembered Networks") {
                ForEach(Array(entries.reversed().enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 8) {
                        Text(verbatim: SettingsText.networkMatchLine(entry.network)).lineLimit(2)
                        Spacer()
                        Text(verbatim: SettingsText.rememberedAction(entry.action)).foregroundStyle(.secondary)
                        Button {
                            history.remove(
                                in: settingsStore, at: \.profiles.rememberedNetworks, name: tr("Remove Network"), saying: tr("Network removed")
                            ) { $0.forget(entry.network) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless).named(tr("Remove Network"), for: SettingsText.networkMatchLine(entry.network))
                    }
                }
            }
        }
    }
}

/// Which profile is on, and the network this Mac is in.
struct NetworkStatusSection: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(QuickControls.self) private var controls
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(
                "Active profile",
                value: SettingsText.activeProfileLine(name: controls.activeProfileName, source: mirror.status.activeProfileState?.source))
            // Without either there is nothing the choice goes before.
            if mirror.status.activeProfileState?.chosenByHand == true, settings.settings.profiles.automaticSwitching || mirror.status.focus?.changedAt != nil {
                Note(SettingsText.choiceByHand(networksChoose: settings.settings.profiles.automaticSwitching))
                Button("Let Focus and Network Choose") { Task { await mirror.releaseProfileChoice() } }
            }
            if mirror.status.activeProfileState?.persisted == false {
                Text("The service could not save the active profile; it applies until the next restart.").font(.caption).foregroundStyle(Theme.ask)
            }
            if let n = mirror.status.networkStatus, let snap = n.snapshot {
                LabeledContent("Network", value: SettingsText.networkLine(snap))
                if let g = snap.gateway { LabeledContent("Gateway", value: g) }
                if let vpn = SettingsText.vpnLine(snap.vpns) { LabeledContent("VPN", value: vpn) }
                if let id = n.matchedProfileID { LabeledContent("Its profile", value: repository.profiles.first { $0.id == id }?.name ?? id) }
                if let o = n.outcome {
                    LabeledContent("Last decision", value: SettingsText.networkOutcome(o, profileID: n.matchedProfileID, active: repository.activeProfileID))
                }
                if let at = n.switchedAt { LabeledContent("Switched", value: at.formatted(date: .abbreviated, time: .shortened)) }
            } else if mirror.isRemote {
                Note("No network has been reported yet.")
            }
        }.labeledContentStyle(.valueAtTheEnd)
    }
}
