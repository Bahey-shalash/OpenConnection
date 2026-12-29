import SwiftUI
import UniformTypeIdentifiers
import PolicyCore
import PolicyWire

/// Settings > Advanced: how rules are made and looked over, what the service keeps, and backups.
struct AdvancedPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(Simulation.self) private var simulation
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(Navigator.self) private var navigator
    @State private var message: String?
    @State private var confirmingDefaults = false
    @State private var restoring = ProcessInfo.processInfo.environment["OPENCONNECTION_SHOW_RESTORE"] == "1"
    private var cannotWatch: Bool { activation.state(.endpointSecurity).isUnavailable }
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.advanced) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Rules") {
                    CheckBlock(
                        "Let me look over new rules",
                        detail: "Rules you make from a question or the Map wait under New, with a blue dot.",
                        isOn: $store.settings.advanced.markNewRulesUnapproved)
                    CheckBlock(
                        "Let me look over new blocklist entries",
                        detail: "Entries that a list update adds are marked with a blue dot.",
                        isOn: $store.settings.advanced.markNewBlocklistEntriesUnapproved)
                    CheckBlock(
                        "Looking at a rule approves it",
                        detail: "Selecting a new rule on the Rules page removes its blue dot. Turn this off to approve rules yourself.",
                        isOn: $store.settings.advanced.approveRulesAutomatically)
                    CheckBlock(
                        "Recognise apps by their location only", detail: "New rules do not check an app's signature, so a replaced copy is not noticed.",
                        isOn: $store.settings.alert.preferPathBasedRules)
                }
                CardSection("Listening Apps") {
                    CheckBlock(
                        "Watch for apps that read network traffic",
                        detail: """
                            Notices apps that listen past the filter, through the Berkeley Packet Filter. Rules about it work only while this is on.
                            """,
                        isOn: Binding(
                            get: { store.settings.advanced.packetFilterMonitoring },
                            set: { on in
                                store.settings.advanced.packetFilterMonitoring = on
                                Task {
                                    if on { await activation.activate(.endpointSecurity) } else { await activation.deactivate(.endpointSecurity) }
                                }
                            })
                    )
                    // A tick left from elsewhere can still be taken away.
                    .disabled(cannotWatch && !store.settings.advanced.packetFilterMonitoring)
                    if cannotWatch {
                        Note("This copy of OpenConnection cannot do this.")
                    } else {
                        LabeledContent("Status", value: activation.state(.endpointSecurity).title).labeledContentStyle(.valueAtTheEnd)
                    }
                }
                if mirror.isRemote {
                    StatisticsSection()
                    EncryptionAndLoggingSection()
                } else {
                    CardSection("Background Service") {
                        ValueRow("Its statistics, encryption key and log appear here once it is connected.") {
                            Button("Open System…") { navigator.open(.status()) }
                        }
                    }
                }
                PolicyFileCard()
                CardSection("Backup") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            BackupExportMenu() { message = $0 }
                            Button("Restore Backup…") { restoring = true }
                        }
                        Note(
                            "A backup file holds rules, rule groups and profiles. The OpenConnection backup also keeps the fields the standard "
                                + "format has no place for. Restoring asks for an administrator password and saves a copy of the current configuration "
                                + "first."
                        )
                    }
                    HStack {
                        Button("Save Rules and Settings…") { export() }
                        Button("Load Rules and Settings…") { importBackup() }.disabled(store.editingLocked)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Restore Default Settings…", role: .destructive) { confirmingDefaults = true }.disabled(store.editingLocked)
                        if let message { Note(message) }
                    }
                }
            }
        }
        .task { await activation.refreshFromSystem() }
        .sheet(isPresented: $restoring) { BackupWizardView() }
        .confirmationDialog("Restore the default settings?", isPresented: $confirmingDefaults, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) {
                store.settings = AppSettings()
                message = tr("Settings were reset. Rules are unchanged.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every choice in Settings goes back to how it was at the start. This cannot be undone. Your rules and profiles stay.")
        }
    }
    private func export() {
        do {
            let data = try repository.exportBackup()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "OpenConnection Configuration.json"
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
                message = tr("Exported to %@.", url.lastPathComponent)
            }
        } catch { message = tr("Export failed: %@", errorText(error)) }
    }
    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try repository.importBackup(Data(contentsOf: url))
            simulation.refresh()
            message = tr("Imported %@.", url.lastPathComponent)
        } catch { message = tr("Import failed: %@", errorText(error)) }
    }
}

/// The state of the service's statistics, and the way back after an older copy was restored.
private struct StatisticsSection: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var confirmingRollback = false
    var body: some View {
        CardSection("Statistics") {
            VStack(alignment: .leading, spacing: 8) {
                if let t = mirror.status.trafficStatus {
                    LabeledContent("Statistics store", value: SettingsText.statisticsState(t.state)).labeledContentStyle(.valueAtTheEnd)
                    if t.state == .rollbackDetected {
                        Banner(
                            text:
                                "An older copy of the statistics was found than the service recorded. New traffic is not recorded and "
                                + "queries are refused until an administrator accepts the restored data. Rules and decisions are not " + "affected.",
                            kind: .problem)
                        Button("Keep the Restored Statistics…") { confirmingRollback = true }
                            .confirmationDialog("Keep the restored statistics?", isPresented: $confirmingRollback) {
                                Button("Keep Restored Statistics") { Task { await mirror.acceptStatisticsRollback() } }
                            } message: {
                                Text(
                                    """
                                    Do this only if you restored this copy yourself: removing files to hide what was recorded looks the same. \
                                    Whatever was recorded after this copy stays lost.
                                    """)
                            }
                        if let m = mirror.syncMessage { Note(m) }
                    }
                    if t.state == .unavailable {
                        Banner(
                            text: "The statistics store could not be opened (wrong key or damaged files). Rules and decisions are not affected.",
                            kind: .problem)
                    }
                    if t.droppedJobs > 0 { Note(tr("%lld statistics events could not be recorded.", count: t.droppedJobs)) }
                } else {
                    Note("No status reported yet.")
                }
                if let p = monitor.feed.statisticsProblem { Note(p) }
            }
        }
    }
}

/// The service's encryption key and log. Shown while the service is connected.
struct EncryptionAndLoggingSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var keyIdentifier = ""
    @State private var showsKey = false
    @State private var confirming = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            CardSection("Encryption") {
                DisclosureGroup("Change the Encryption Key", isExpanded: $showsKey.moving(.standard)) { keyChange }
            }
            CardSection("Logging") {
                if mirror.status.logCategories.isEmpty { Button("Load Categories") { Task { await mirror.refreshLogCategories() } } }
                ForEach(mirror.status.logCategories, id: \.name) { c in
                    HStack {
                        Text(c.name.capitalized)
                        Spacer()
                        Picker(
                            c.name.capitalized, selection: Binding(get: { c.level }, set: { l in Task { await mirror.setLogCategory(c.name, level: l) } })
                        ) { ForEach(LogLevel.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) } }.labelsHidden().fixedSize()
                    }
                }
                if !mirror.status.logCategories.isEmpty {
                    Menu("Set All Categories To") {
                        ForEach(LogLevel.allCases, id: \.self) { l in Button(l.title) { Task { await mirror.setLogCategory("*", level: l) } }
                        }
                    }.fixedSize()
                }
                Note(
                    """
                    Messages never contain secrets. Anything that names an app, address or rule is marked private in the log. Only an \
                    administrator may change this.
                    """
                )
            }
        }
        .confirmationDialog("Use the new key?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Use New Key") { change() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("If the new key cannot be read later, your rules cannot be opened. Make a backup first.")
        }
    }

    private var key: String { keyIdentifier.trimmingCharacters(in: .whitespaces) }
    private var keyChange: some View {
        VStack(alignment: .leading, spacing: 8) {
            Note("Your rules and settings are saved encrypted. Here they are saved again with another key that is already on this Mac.")
            HStack {
                TextField("Name of the new key", text: $keyIdentifier).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                    .onSubmit { if !key.isEmpty, !busy { confirming = true } }
                if busy { ProgressView().controlSize(.small) }
                Button("Use New Key…") { confirming = true }.disabled(busy || key.isEmpty)
            }
            if let r = mirror.status.lastRecrypt {
                Note(tr("Rewritten under “%@”: %@. Revision %lld.", r.keyIdentifier, r.rewritten.joined(separator: ", "), Int(r.revision)))
            }
            Note("Only an administrator can do this.")
        }
        .padding(.top, Theme.Spacing.pt8)
    }
    private func change() {
        busy = true
        Task {
            _ = await mirror.recryptConfiguration(newKeyIdentifier: key)
            busy = false
        }
    }
}
