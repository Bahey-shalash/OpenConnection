import SwiftUI
import UniformTypeIdentifiers
import PolicyCore
import PolicyWire

struct AdvancedPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(Simulation.self) private var simulation
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @State private var message: String?
    @State private var confirmingRollback = false
    @State private var restoring = ProcessInfo.processInfo.environment["OPENCONNECTION_SHOW_RESTORE"] == "1"
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.advanced) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Review") {
                    CheckBlock(
                        "Mark new rules as unapproved",
                        detail:
                            "New rules from a connection alert or the Network Monitor wait for your review.",
                        isOn: $store.settings.advanced.markNewRulesUnapproved)
                    CheckBlock(
                        "Mark new blocklist entries as unapproved",
                        detail: "New list entries wait for your review.",
                        isOn: $store.settings.advanced.markNewBlocklistEntriesUnapproved)
                    CheckBlock(
                        "Approve rules automatically when selected",
                        detail: "Looking at a new rule counts as reviewing it.",
                        isOn: $store.settings.advanced.approveRulesAutomatically)
                    CheckBlock(
                        "Prefer path-based rules", detail: "New rules match a program by its path only, not by its code signature.",
                        isOn: $store.settings.alert.preferPathBasedRules)
                }
                CardSection("Packet Filter Monitoring") {
                    CheckBlock(
                        "Monitor access to the Berkeley Packet Filter", detail: "Rules for the packet filter are ineffective while monitoring is off.",
                        isOn: Binding(
                            get: { store.settings.advanced.packetFilterMonitoring },
                            set: { on in
                                store.settings.advanced.packetFilterMonitoring = on
                                Task {
                                    if on { await activation.activate(.endpointSecurity) } else { await activation.deactivate(.endpointSecurity) }
                                }
                            }))
                    LabeledContent("Extension", value: activation.state(.endpointSecurity).title)
                }
                CardSection("Statistics") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let t = mirror.status.trafficStatus {
                            LabeledContent("Statistics store", value: SettingsText.statisticsState(t.state))
                            if t.state == .rollbackDetected {
                                Banner(
                                    text:
                                        "An older copy of the statistics was found than the service recorded. New traffic is not recorded and "
                                        + "queries are refused until an administrator accepts the restored data. Rules and decisions are not " + "affected.",
                                    tint: .red)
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
                                    tint: .red)
                            }
                            if t.droppedJobs > 0 { Note(tr("%lld statistics events could not be recorded.", count: t.droppedJobs)) }
                        } else {
                            Note(mirror.isRemote ? "No status reported yet." : "Statistics are kept by the policy service.")
                        }
                        if let p = monitor.feed.statisticsProblem { Note(p) }
                    }
                }
                EncryptionAndLoggingSection()
                CardSection("Diagnostics") { CheckBlock("Keep a diagnostic log", isOn: $store.settings.advanced.keepDiagnosticLog) }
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
                        Button("Export App State (JSON)…") { export() }
                        Button("Import App State (JSON)…") { importBackup() }.disabled(store.editingLocked)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Restore Default Settings", role: .destructive) {
                            store.settings = AppSettings()
                            message = tr("Settings were reset. Rules are unchanged.")
                        }
                        if let message { Note(message) }
                    }
                }
            }
        }
        .sheet(isPresented: $restoring) { BackupWizardView() }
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
        } catch { message = tr("Export failed: %@", String(describing: error)) }
    }
    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try repository.importBackup(Data(contentsOf: url))
            simulation.refresh()
            message = tr("Imported %@.", url.lastPathComponent)
        } catch { message = tr("Import failed: %@", String(describing: error)) }
    }
}

struct EncryptionAndLoggingSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var keyIdentifier = ""
    @State private var confirming = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            CardSection("Re-encrypt configuration") {
                if !mirror.isRemote {
                    Note("Connect the policy service. An administrator can rewrite its encrypted files under a new key.")
                } else {
                    HStack {
                        TextField("New key identifier", text: $keyIdentifier).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                        Button(busy ? "Re-encrypting…" : "Re-encrypt…") { confirming = true }.disabled(
                            busy || keyIdentifier.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let r = mirror.status.lastRecrypt {
                        Note(tr("Rewritten under “%@”: %@. Revision %lld.", r.keyIdentifier, r.rewritten.joined(separator: ", "), Int(r.revision)))
                    }
                    Note(
                        "The service rewrites its configuration, settings, state and remembered signatures. It needs the new key to exist, and "
                            + "only an administrator may ask."
                    )
                }
            }
            CardSection("Logging") {
                if !mirror.isRemote {
                    Note("The policy service writes to the system log. Connect it to change how much it writes.")
                } else {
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
                        "Messages never contain secrets. Anything that names a program, address or rule is marked private in the log. Only an "
                            + "administrator may change this."
                    )
                }
            }
        }
        .confirmationDialog("Re-encrypt the configuration?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Re-encrypt") {
                busy = true
                Task {
                    _ = await mirror.recryptConfiguration(newKeyIdentifier: keyIdentifier.trimmingCharacters(in: .whitespaces))
                    busy = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("If the service cannot read the new key afterwards, the configuration cannot be opened. Make a backup first.")
        }
    }
}
