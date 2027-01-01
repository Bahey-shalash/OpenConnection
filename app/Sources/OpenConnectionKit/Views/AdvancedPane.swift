import SwiftUI
import UniformTypeIdentifiers
import PolicyCore
import PolicyWire

/// Settings > Advanced: how rules are made and looked over, what the service keeps, saving and loading, and a fold for developers.
struct AdvancedPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(Navigator.self) private var navigator
    @Environment(BackupController.self) private var backup
    @State private var message: String?
    @State private var exported: String?
    @State private var saved: String?
    @State private var loadProblem: String?
    @State private var droppedBackup: DroppedURL?
    @State private var droppedPolicy: DroppedURL?
    @State private var confirmingDefaults = false
    @State private var restoring = DevelopmentSwitches.current["OPENCONNECTION_SHOW_RESTORE"] == "1"
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.advanced) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Rules") {
                    CheckBlock(
                        "Let me look over new rules",
                        detail: "Rules you write or import yourself, and answers that last forever, wait under New, with a blue dot.",
                        isOn: $store.settings.advanced.markNewRulesUnapproved)
                    CheckBlock(
                        "Let me look over new blocklist entries",
                        detail: "Entries that you add from a file are marked with a blue dot. Lists from the web are not.",
                        isOn: $store.settings.advanced.markNewBlocklistEntriesUnapproved)
                    CheckBlock(
                        "Looking at a rule approves it",
                        detail: "Selecting a new rule on the Rules page removes its blue dot. Turn this off to approve rules yourself.",
                        isOn: $store.settings.advanced.approveRulesAutomatically)
                    CheckBlock(
                        "Recognise apps by their location only", detail: "New rules do not check an app's signature, so a replaced copy is not noticed.",
                        isOn: $store.settings.alert.preferPathBasedRules)
                    Button("Show New Rules") { navigator.open(.rules(.unapproved)) }
                }
                if mirror.isRemote {
                    StatisticsSection()
                } else {
                    CardSection("Background Service") {
                        ValueRow("Its statistics, encryption key and log appear here once it is connected.") {
                            Button("Open System…") { navigator.open(.status()) }
                        }
                    }
                }
                saveAndLoad
                CardSection("Start Over") {
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Restore Default Settings…", role: .destructive) { confirmingDefaults = true }.disabled(store.editingLocked)
                        if let message { Note(message).spoken(message) }
                    }
                }
                developers
            }
            .motion(.standard, value: backup.loaded)
            .takes("Load This File", accepting: [.file], isOff: store.editingLocked) { items in take(items.compactMap(\.file)) }
        }
        .task { await activation.refreshFromSystem() }
        .sheet(isPresented: $restoring) { BackupWizardView() }
        .sheet(item: $droppedBackup) { BackupWizardView(file: $0.url) }
        .sheet(item: $droppedPolicy) { PolicyFileSheet(file: $0.url) }
        .confirmationDialog("Restore the default settings?", isPresented: $confirmingDefaults, titleVisibility: .visible) {
            Button("Restore Defaults", role: .destructive) {
                store.restoreDefaults()
                message = tr("Settings were reset. Rules are unchanged.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                Every choice in Settings goes back to how it was at the start. This cannot be undone. Your rules and profiles stay, and so does the \
                answer for apps you have not decided about.
                """)
        }
    }
    /// The two ways to keep and bring back everything, each with when to use it. Lists as text files are for experts, further down.
    private var saveAndLoad: some View {
        CardSection("Save and Load") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Everything, in one file").fontWeight(.medium)
                Note("Use this to keep a copy or to move to another Mac. Loading replaces your rules and settings, and Go Back undoes it.")
                HStack {
                    Button("Save Rules and Settings…") { export() }
                    Button("Load Rules and Settings…") { chooseRules() }.disabled(settingsStore.editingLocked)
                }
                if let saved { Note(saved).spoken(saved) }
                if let loaded = backup.loaded { LoadResult(loaded: loaded, problem: $loadProblem).transition(.card) }
                if let loadProblem { ProblemText(loadProblem) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Backup file (.lsbackup)").fontWeight(.medium)
                Note(
                    "Use this to exchange rules, rule groups and profiles with apps that read this format. Restoring asks for an administrator "
                        + "password and saves a copy of what you have first.")
                HStack {
                    BackupExportMenu() { exported = $0 }
                    Button("Restore Backup…") { restoring = true }.disabled(settingsStore.editingLocked)
                }
                if let exported { Note(exported).spoken(exported) }
            }
        }
    }
    /// What only somebody who looks under the hood needs, closed until asked for.
    private var developers: some View {
        DisclosureGroup("For Developers", isExpanded: settingsStore.fold("developers").moving(.standard)) {
            VStack(alignment: .leading, spacing: 22) {
                PolicyFileCard()
                if mirror.isRemote { EncryptionAndLoggingSection() }
            }
            .padding(.top, Theme.Spacing.pt8)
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
                saved = tr("Saved to %@.", url.lastPathComponent)
            }
        } catch { saved = tr("Could not save the file: %@", errorText(error)) }
    }
    private func chooseRules() {
        if let url = OpenPanelByName.ask(for: ["json"]) { load(url) }
    }
    private func load(_ url: URL) {
        (loadProblem, saved) = (nil, nil)
        do {
            try backup.loadRules(Data(contentsOf: url), name: url.lastPathComponent)
        } catch {
            loadProblem = tr("Import failed: %@", errorText(error))
            return
        }
        Task {
            do { try await backup.confirmLoaded() } catch { loadProblem = tr("Import failed: %@", errorText(error)) }
        }
    }
    /// A file from the Finder goes where its kind belongs.
    private func take(_ files: [URL]) {
        guard let url = files.first else { return }
        loadProblem = nil
        do {
            switch DroppedFile(try Data(contentsOf: url)) {
            case .rulesAndSettings: load(url)
            case .policy: droppedPolicy = DroppedURL(url: url)
            case .backup: droppedBackup = DroppedURL(url: url)
            }
        } catch { loadProblem = tr("Import failed: %@", errorText(error)) }
    }
}

private struct DroppedURL: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The state of the service's statistics, and the way back after an older copy was restored.
private struct StatisticsSection: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(Navigator.self) private var navigator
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
                            text:
                                "The statistics cannot be read, so new traffic is not recorded. Rules and decisions are not affected. If the files are "
                                + "damaged, an administrator can start afresh: choose “Erase History…” in the History settings.",
                            kind: .problem)
                        Button("Open History Settings") { navigator.showSettings(.monitor) }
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
    @Environment(SettingsStore.self) private var settingsStore
    @State private var confirming = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Only an administrator may change what is here. Without this a refused change just jumped back.
            if let problem = mirror.syncMessage { Banner(text: problem).spoken(tr(problem)) }
            CardSection("Encryption") {
                DisclosureGroup("Change the Encryption Key", isExpanded: settingsStore.fold("key").moving(.standard)) { keyChange }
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
                TextField("Name of the new key", text: $keyIdentifier).accessibilityLabel("Name of the new key").textFieldStyle(.roundedBorder).frame(
                    maxWidth: 300
                )
                .onSubmit { if !key.isEmpty, !busy { confirming = true } }
                if busy { ProgressView().controlSize(.small) }
                Button("Use New Key…") { confirming = true }.disabled(busy || key.isEmpty)
            }
            if let r = mirror.status.lastRecrypt {
                let names = r.rewritten.map(SettingsText.storeName).joined(separator: ", ")
                Note(tr("Rewritten under “%@”: %@. Revision %lld.", r.keyIdentifier, names, Int(r.revision)))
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

/// What "Load Rules and Settings…" replaced, with the way back. It asks first when that would lose changes made since.
private struct LoadResult: View {
    @Environment(BackupController.self) private var backup
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(Navigator.self) private var navigator
    @Environment(ChangeHistory.self) private var history
    let loaded: LoadedRules
    @Binding var problem: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Loaded \(loaded.fileName). Rules before: \(loaded.rulesBefore), now: \(loaded.rulesAfter).")
                if loaded.changedProtection { Text("It also changed protection settings.").foregroundStyle(Theme.ask) }
                ForEach(loaded.ownerNotes, id: \.self) { Text(verbatim: $0).foregroundStyle(Theme.ask) }
                if settingsStore.editingLocked {
                    Text("Rule editing is off now. To go back, turn it on in Security.").foregroundStyle(Theme.ask)
                    Button("Open Security") { navigator.showSettings(.security) }.buttonStyle(.link)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Go Back") { goBack(confirmed: false) }.disabled(settingsStore.editingLocked)
        }
        .confirmationDialog("Go back to before the file was loaded?", isPresented: asks, titleVisibility: .visible) {
            Button("Go Back", role: .destructive) { goBack(confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Rules or settings changed after the file was loaded. Those changes will be lost. A copy of them is at \(backup.goBackCopyPath ?? "")."
            )
        }
    }
    private var asks: Binding<Bool> { Binding(get: { backup.goBackCopyPath != nil }, set: { if !$0 { backup.keepChanges() } }) }
    private func goBack(confirmed: Bool) {
        do {
            if confirmed { try backup.confirmGoBack() } else { try backup.goBack() }
            problem = nil
        } catch { return problem = errorText(error) }
        // The line with the button went away, unless it asks first. It comes back when the service refuses.
        guard backup.loaded == nil else { return }
        Task {
            do {
                try await backup.confirmWentBack()
                history.say(tr("Everything is as it was before the file was loaded."))
            } catch { problem = errorText(error) }
        }
    }
}
