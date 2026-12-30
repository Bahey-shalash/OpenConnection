import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

// MARK: inspectors shown while no rule is selected in a group, blocklist or profile

/// Title line of a group, blocklist or profile inspector.
private struct GroupInspectorTitle: View {
    let title: String
    let symbol: String
    let tint: Color
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.white).frame(width: 34, height: 34)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8)).accessibilityHidden(true)
            Text(verbatim: title).font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.tail).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
    }
}

struct GroupInspector: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    let groupID: String
    @Binding var error: String?
    @State private var name = ""
    @State private var details = ""
    @State private var importStrategy: RuleImportStrategy?
    @State private var confirmDelete = false
    @FocusState private var typing: Bool
    private var enabled: Bool { repository.groups.first { $0.id == groupID }?.enabled ?? false }
    private var nameProblem: String? { screen.groupNameProblem(name, of: groupID) }

    var body: some View {
        Form {
            Section {
                GroupInspectorTitle(title: repository.groupName(groupID), symbol: "folder", tint: Theme.Kind.group.tint)
                if let d = repository.groupMetadata[groupID]?.details, !d.isEmpty {
                    Text(verbatim: d).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Rules in this group switch on and off together.").foregroundStyle(.secondary)
                }
            }
            Section("Group") {
                TextField("Group name", text: $name).focused($typing).onSubmit(commit).onExitCommand(perform: load)
                if let nameProblem { ProblemText(nameProblem) }
                TextField("Description", text: $details, axis: .vertical).lineLimit(2...5).focused($typing).onSubmit(commit).onExitCommand(perform: load)
                Toggle(
                    "Active",
                    isOn: Binding(
                        get: { enabled },
                        set: { on in
                            run(on ? tr("Turn On Group") : tr("Turn Off Group")) { try repository.setGroupEnabled(on, groupID: groupID) }
                        }))
                SubscriptionStatusLine(groupID: groupID)
            }.disabled(settingsStore.editingLocked)
            ProfileApplicability(groupID: groupID, error: $error)
            Section("Rules") {
                LabeledContent("Import rules") {
                    Menu("Choose File…") {
                        Button("Merge, Prefer Existing") { importStrategy = .retainExisting }
                        Button("Merge, Prefer Imported") { importStrategy = .preferImported }
                        Button("Replace Existing Rules") { importStrategy = .replaceGroup }
                    }.fixedSize().disabled(settingsStore.editingLocked)
                }
                Button("Export Rules…") { export() }
                Button("Delete Group", role: .destructive) {
                    // Only a group with rules leaves something to choose.
                    if repository.rules(inGroup: groupID).isEmpty { remove(deleteRules: true) } else { confirmDelete = true }
                }.disabled(settingsStore.editingLocked)
            }
        }
        .formStyle(.grouped).motion(.standard, value: nameProblem)
        .onAppear(perform: load)
        // What was typed is kept when the field or the page is left.
        .onChange(of: typing) { if !typing { commit() } }
        .onDisappear(perform: commit)
        .onChange(of: repository.groupMetadata[groupID]) { load() }
        .choosesFile(for: $importStrategy, allowedContentTypes: [.json]) { strategy, result in
            do {
                guard let rules = RuleFile.rules(at: try result.get()) else {
                    error = tr("This file holds no rules.")
                    return
                }
                try history.perform(tr("Import Rules"), saying: tr("%lld rules imported", count: rules.count)) {
                    _ = try screen.importRules(rules, into: groupID, named: "", strategy: strategy)
                }
            } catch { self.error = tr("Import failed: %@", errorText(error)) }
        }
        .confirmationDialog("Delete \(repository.groupName(groupID))?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Group and Its Rules", role: .destructive) { remove(deleteRules: true) }
            Button("Delete Group, Keep Rules Disabled") { remove(deleteRules: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Kept rules leave the group, are turned off and wait under New.")
        }
    }
    private func load() {
        name = repository.groupName(groupID)
        details = repository.groupMetadata[groupID]?.details ?? ""
    }
    private func commit() {
        guard repository.groups.contains(where: { $0.id == groupID }),
            name != repository.groupName(groupID) || details != (repository.groupMetadata[groupID]?.details ?? "")
        else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, nameProblem == nil else { return load() }
        run(tr("Rename Group")) { try repository.renameGroup(groupID, name: name, details: details) }
    }
    private func remove(deleteRules: Bool) {
        run(tr("Delete Group"), saying: tr("Group deleted")) { try repository.deleteGroup(groupID, deleteRules: deleteRules) }
    }
    private func run(_ name: String, saying: String? = nil, _ change: () throws -> Void) {
        do {
            try history.perform(name, saying: saying, change)
            simulation.refresh()
        } catch {
            self.error = errorText(error)
            load()
        }
    }
    private func export() {
        do {
            let data = try repository.exportRules(inGroup: groupID)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(repository.groupName(groupID)).json"
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
                history.say(tr("Saved %@", url.lastPathComponent))
            }
        } catch { self.error = errorText(error) }
    }
}

/// "Applies in profiles": one switch per profile. A list or group applies in every profile unless a profile switches it off,
/// so Work can let Microsoft telemetry through while Home keeps blocking it.
private struct ProfileApplicability: View {
    @Environment(RuleRepository.self) private var repository
    let groupID: String
    @Binding var error: String?
    private var group: RuleGroup? { repository.groups.first { $0.id == groupID } }
    var body: some View {
        Section("Applies in profiles") {
            if repository.profiles.isEmpty {
                Text("There are no profiles yet, so this applies everywhere. Create a profile to let it through in one situation only.").font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(repository.shownProfiles, id: \.id) { p in ProfileSwitchRow(profile: p, groupID: groupID, error: $error) }
                Text(
                    group?.enabled == true
                        ? "Switch a profile off to let this through while that profile is active. It keeps applying in every other profile."
                        : "Switched off everywhere. Turn it on above to choose per profile."
                ).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Whether a list or group applies while one profile is active.
private struct ProfileSwitchRow: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    let profile: Profile
    let groupID: String
    @Binding var error: String?
    private var group: RuleGroup? { repository.groups.first { $0.id == groupID } }
    private var applies: Bool { !(group?.disabledInProfiles?.contains(profile.id) ?? false) }
    var body: some View {
        Toggle(isOn: Binding(get: { applies }, set: { set($0) })) {
            HStack(spacing: 6) {
                Image(systemName: repository.activeProfileID == profile.id ? "person.crop.square.fill" : "person.crop.square")
                    .foregroundStyle(Theme.Kind.profile.tint).accessibilityHidden(true)
                Text(verbatim: profile.name)
                if repository.activeProfileID == profile.id { PillBadge(text: tr("active now"), tint: Theme.Kind.profile.tint) }
                Spacer(minLength: 0)
                Text(verbatim: repository.group(groupID, appliesIn: profile.id) ? tr("applies") : tr("let through")).font(.caption)
                    .foregroundStyle(.secondary)
            }
        }.toggleStyle(.switch).disabled(settingsStore.editingLocked || group?.enabled != true)
    }
    private func set(_ on: Bool) {
        do {
            try history.perform(tr("Change Profiles of a List")) { try repository.setGroup(groupID, disabled: !on, inProfile: profile.id) }
            simulation.refresh()
        } catch { self.error = errorText(error) }
    }
}

struct BlocklistInspector: View {
    @Environment(ListDownloader.self) private var lists
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(ChangeHistory.self) private var history
    let groupID: String
    @Binding var error: String?
    let importing: () -> Void
    @State private var updating = false
    @State private var confirmDelete = false
    private var meta: GroupMetadata? { repository.groupMetadata[groupID] }
    private var enabled: Bool { repository.groups.first { $0.id == groupID }?.enabled ?? false }
    private var builtIn: BuiltInBlocklist? { meta?.builtInID.flatMap { id in BuiltInBlocklists.catalogue.first { $0.id == id } } }
    private var kindText: String { BlocklistFacts.originText(builtIn: builtIn, kind: meta?.kind ?? .local) }

    var body: some View {
        let entries = repository.rules(inGroup: groupID)
        Form {
            Section {
                GroupInspectorTitle(
                    title: builtIn.map { tr($0.name) } ?? repository.groupName(groupID), symbol: builtIn != nil ? "eye.slash" : "hand.raised",
                    tint: Theme.Kind.blocklist.tint)
                Label {
                    Text(verbatim: kindText).textSelection(.enabled)
                } icon: {
                    Image(systemName: builtIn != nil ? "shippingbox" : meta?.subscriptionURL != nil ? "arrow.down.circle" : "doc.text")
                }.font(.callout).foregroundStyle(.secondary)
                if let d = meta?.details, !d.isEmpty { Text(verbatim: d).foregroundStyle(.secondary) }
                Text("Blocklist entries only block. Override one with a higher-priority allow rule.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Blocking") {
                Toggle(
                    isOn: Binding(
                        get: { enabled },
                        set: { on in
                            run(on ? tr("Turn On Blocklist") : tr("Turn Off Blocklist")) { try repository.setGroupEnabled(on, groupID: groupID) }
                        })
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(enabled ? "On: these sites are blocked" : "Off: this list is ignored").font(.headline)
                        Text(
                            enabled
                                ? "\(entries.count.formatted()) entries are blocked in every profile, except those below that switch it off."
                                : "No entry of this list is checked."
                        ).font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.switch).disabled(settingsStore.editingLocked)
            }
            ProfileApplicability(groupID: groupID, error: $error)
            Section("Details") {
                RuleFactsGrid(facts: facts(entries))
                SubscriptionStatusLine(groupID: groupID)
                if let e = meta?.lastError { Banner(text: e) }
            }
            Section("Actions") {
                if let item = builtIn {
                    Button {
                        reload(item)
                    } label: {
                        Label("Reload from File", systemImage: "arrow.clockwise")
                    }.disabled(settingsStore.editingLocked)
                    Text("Reads blocklists/\(item.id).txt again. Your on/off choices stay.").font(.caption).foregroundStyle(.secondary)
                }
                if (meta?.subscriptionURL != nil && (mirror.isRemote || lists.canDownloadLocally)) || mirror.subscription(forGroup: groupID) != nil {
                    Button(updating ? "Updating…" : "Update Now") { Task { await update() } }.disabled(updating)
                }
                Button("Import List File…", action: importing).disabled(settingsStore.editingLocked)
                Button("Remove Blocklist", role: .destructive) {
                    // A list that Undo cannot bring back whole is asked about first.
                    if noWayBack == nil { remove() } else { confirmDelete = true }
                }.disabled(settingsStore.editingLocked)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(repository.groupName(groupID))?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove Blocklist", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if noWayBack == .partlyLoaded {
                Text("Only part of this list is loaded here, so Undo cannot bring it back.")
            } else {
                Text("This removes its \(repository.rules(inGroup: groupID).count) entries.")
            }
        }
    }

    private var noWayBack: BlocklistChanges.NoWayBack? {
        BlocklistChanges.noWayBack(entries: repository.rules(inGroup: groupID).count, notLoaded: mirror.partialBlocklists[groupID])
    }
    private func reload(_ item: BuiltInBlocklist) {
        run(tr("Reload from File"), saying: tr("List read again")) { try repository.installBuiltIn(item) }
    }
    private func remove() {
        run(tr("Remove Blocklist"), saying: tr("Blocklist removed")) { try repository.deleteGroup(groupID, deleteRules: true) }
    }
    private func run(_ name: String, saying: String? = nil, _ change: () throws -> Void) {
        do {
            try history.perform(name, saying: saying, change)
            simulation.refresh()
        } catch { self.error = errorText(error) }
    }

    private func facts(_ entries: [Rule]) -> [(String, String)] {
        BlocklistFacts.rows(
            entries: entries, meta: meta, builtIn: builtIn, notLoaded: mirror.partialBlocklists[groupID], metadata: { repository.metadata(for: $0) })
    }

    private func update() async {
        if mirror.isRemote, let info = mirror.subscription(forGroup: groupID) {
            updating = true
            defer { updating = false }
            do {
                let r = try await mirror.updateSubscription(info, force: false)
                repository.updateGroupMetadata(groupID) {
                    $0.lastChecked = repository.now
                    $0.lastError = r.outcome == .failed ? SubscriptionText.outcome(r) : nil
                }
                history.say(SubscriptionText.outcome(r))
            } catch { self.error = errorText(error) }
            return
        }
        guard let text = meta?.subscriptionURL else { return }
        updating = true
        defer { updating = false }
        do {
            let url = try BlocklistParser.validateSubscriptionURL(text)
            let data = try await lists.fetch(url: url)
            try history.perform(tr("Update List"), saying: tr("List updated")) {
                _ = try repository.importBlocklist(data, name: repository.groupName(groupID), into: groupID, subscriptionURL: text)
            }
            simulation.refresh()
        } catch {
            repository.updateGroupMetadata(groupID) {
                $0.lastChecked = repository.now
                $0.lastError = errorText(error)
            }
            history.say(errorText(error))
        }
    }
}

struct ProfileInspector: View {
    @Environment(ProfileController.self) private var profiles
    @Environment(QuickControls.self) private var controls
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    let profileID: String
    @Binding var error: String?
    @FocusState private var typingName: Bool
    @State private var name = ""
    @State private var newSSID = ""
    @State private var newVPN = ""
    @State private var confirmDelete = false
    private var profile: Profile? { repository.profiles.first { $0.id == profileID } }
    private var nameProblem: String? { screen.profileNameProblem(name, of: profileID) }

    var body: some View {
        if let profile {
            Form {
                Section {
                    GroupInspectorTitle(title: profile.name, symbol: "person.crop.square", tint: Theme.Kind.profile.tint)
                    Text("Rules that apply only while this profile is active.").foregroundStyle(.secondary)
                }
                Section("Profile") {
                    TextField("Profile name", text: $name).focused($typingName).onSubmit(rename).onExitCommand { name = profile.name }
                        .disabled(settingsStore.editingLocked)
                    if let nameProblem { ProblemText(nameProblem) }
                    Toggle(
                        "Active", isOn: Binding(get: { repository.activeProfileID == profileID }, set: { on in controls.activateProfile(on ? profileID : nil) })
                    )
                    Picker(
                        "When a new app connects",
                        selection: Binding(get: { profile.mode }, set: { m in run(tr("Change Profile")) { try profiles.setMode(m, for: profileID) } })
                    ) {
                        ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
                    }
                }
                Section("Turns On by Itself on These Networks") {
                    if profile.networks.isEmpty { Text("No networks assigned.").foregroundStyle(.secondary) }
                    ForEach(Array(profile.networks.enumerated()), id: \.offset) { i, n in
                        HStack {
                            Image(systemName: n.vpnRemoteHostname != nil ? "lock.shield" : "wifi").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(verbatim: SettingsText.networkMatchLine(n)).lineLimit(2)
                            Spacer()
                            Button {
                                run(tr("Remove Network"), saying: tr("Network removed")) { try profiles.removeNetwork(at: i, from: profileID) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).named(tr("Remove Network"), for: SettingsText.networkMatchLine(n))
                        }
                    }
                    HStack {
                        TextField("Wi-Fi name", text: $newSSID).onSubmit(addWiFi)
                        Button("Add Wi-Fi", action: addWiFi).disabled(newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    HStack {
                        TextField("VPN server", text: $newVPN).onSubmit(addVPN)
                        Button("Add VPN", action: addVPN).disabled(newVPN.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text("Automatic switching needs Location Services for Wi-Fi names and is controlled in Settings under Profiles.").font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Delete Profile", role: .destructive) {
                        // Only a profile with rules leaves something to choose.
                        if repository.rules.contains(where: { $0.profileID == profileID }) { confirmDelete = true } else { delete(rules: true) }
                    }.disabled(settingsStore.editingLocked)
                }
            }
            .formStyle(.grouped).motion(.standard, value: nameProblem)
            .onAppear { name = profile.name }.onChange(of: profile.name) { name = profile.name }
            .onChange(of: typingName) { if !typingName { rename() } }
            .onDisappear(perform: rename)
            .confirmationDialog("Delete \(profile.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Profile and Its Rules", role: .destructive) { delete(rules: true) }
                Button("Delete Profile, Keep Rules Disabled") { delete(rules: false) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
    private func addWiFi() {
        let typed = newSSID.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        run(tr("Add Network")) {
            try profiles.addNetwork(NetworkMatch(wifiSSID: typed), to: profileID)
            newSSID = ""
        }
    }
    private func addVPN() {
        let typed = newVPN.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return }
        run(tr("Add Network")) {
            try profiles.addNetwork(NetworkMatch(vpnRemoteHostname: typed), to: profileID)
            newVPN = ""
        }
    }
    private func rename() {
        guard let profile, name != profile.name else { return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, nameProblem == nil else {
            name = profile.name
            return
        }
        run(tr("Rename Profile")) { try profiles.rename(profileID, to: name) }
    }
    private func delete(rules: Bool) {
        run(tr("Delete Profile"), saying: tr("Profile deleted")) { try repository.deleteProfile(profileID, deleteRules: rules) }
        simulation.refresh()
    }
    private func run(_ name: String, saying: String? = nil, _ work: () throws -> Void) {
        do { try history.perform(name, saying: saying, work) } catch { self.error = errorText(error) }
    }
}

// MARK: creation sheets

struct NewGroupSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @FocusState private var nameFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var details = ""
    @State private var active = true
    @State private var error: String?
    var onCreated: (RuleGroup) -> Void
    private var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && screen.groupNameProblem(name) == nil }
    var body: some View {
        SheetPage("New Rule Group", text: "Rules in this group switch on and off together.", problem: screen.groupNameProblem(name) ?? error) {
            CardSection {
                RowField("Name", prompt: "Untitled Rule Group", text: $name).focused($nameFocused)
                ValueRow("Description") {
                    TextField("Description", text: $details, axis: .vertical).labelsHidden().accessibilityLabel("Description").lineLimit(2...5).textFieldStyle(
                        .roundedBorder
                    ).frame(width: 260)
                }
                RowSwitch("Active", isOn: $active)
            }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create Group") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
        }
        .onAppear { nameFocused = true }
    }
    private func create() {
        do {
            let group = try history.perform(tr("New Rule Group")) { try repository.addGroup(name: name, details: details, enabled: active) }
            onCreated(group)
            dismiss()
        } catch { self.error = errorText(error) }
    }
}

struct NewBlocklistSheet: View {
    @Environment(ListDownloader.self) private var lists
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var name: String
    @State private var url: String
    @State private var error: String?
    @State private var busy = false
    var onCreated: (RuleGroup) -> Void
    /// `name` and `url` prefill the form, for a suggested public list.
    init(name: String = "", url: String = "", onCreated: @escaping (RuleGroup) -> Void) {
        self.onCreated = onCreated
        _name = State(initialValue: name)
        _url = State(initialValue: url)
    }
    /// What is wrong with what is typed so far.
    private var typedProblem: String? {
        if let taken = screen.groupNameProblem(name) { return taken }
        let typed = url.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        do { _ = try BlocklistParser.validateSubscriptionURL(typed) } catch { return errorText(error) }
        return nil
    }
    var body: some View {
        SheetPage(
            "Add an Online List", text: "The list comes from the site that offers it and is kept up to date. It can only block.", problem: typedProblem ?? error
        ) {
            CardSection {
                RowField("Name", text: $name).focused($nameFocused)
                RowField("Web address", prompt: "https://example.com/list.txt", text: $url)
            }
            Note("If the list cannot be downloaded now, it starts empty and you can fill it from a file.")
        } buttons: {
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(busy ? "Adding…" : "Add Online List") { Task { await add() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                busy || name.trimmingCharacters(in: .whitespaces).isEmpty || url.isEmpty || typedProblem != nil)
        }
        .onAppear { nameFocused = true }
    }
    private func add() async {
        busy = true
        defer { busy = false }
        if mirror.isRemote {
            do {
                _ = try await mirror.addSubscription(url: url, name: name, kind: .blocklist)
                if let g = repository.blocklists.first(where: { repository.groupName($0.id) == name.trimmingCharacters(in: .whitespacesAndNewlines) }) {
                    onCreated(g)
                }
                dismiss()
            } catch { self.error = errorText(error) }
            return
        }
        do {
            let valid = try BlocklistParser.validateSubscriptionURL(url.trimmingCharacters(in: .whitespaces))
            // Fetched first, so that the new list and its entries are one step to undo.
            var fetched: Result<Data, Error>?
            // Without a downloader the list stays empty, to be filled from a file; no download is tried.
            if lists.canDownloadLocally {
                do { fetched = .success(try await lists.fetch(url: valid)) } catch { fetched = .failure(error) }
            }
            let group = try history.perform(tr("Add Online List")) {
                let group = try repository.addGroup(name: name, kind: .subscribed, isBlocklist: true, subscriptionURL: valid.absoluteString)
                do {
                    if let data = try fetched?.get() {
                        _ = try repository.importBlocklist(data, name: name, into: group.id, subscriptionURL: valid.absoluteString)
                    }
                } catch {
                    repository.updateGroupMetadata(group.id) {
                        $0.lastChecked = repository.now
                        $0.lastError = errorText(error)
                    }
                }
                return group
            }
            onCreated(group)
            dismiss()
        } catch { self.error = errorText(error) }
    }
}

struct NewProfileSheet: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ProfileController.self) private var profiles
    @Environment(QuickControls.self) private var controls
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var name = ""
    @State private var mode: OperationMode = .interactive
    @State private var active = false
    @State private var networks: [String] = []
    @State private var newSSID = ""
    @State private var error: String?
    var onCreated: (Profile) -> Void
    private var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && screen.profileNameProblem(name) == nil }
    var body: some View {
        SheetPage(
            "New Profile", text: "A profile adds its own rules while it is on, for example at work or on the road.",
            problem: screen.profileNameProblem(name) ?? error
        ) {
            CardSection {
                RowField("Name", prompt: "Untitled Profile", text: $name).focused($nameFocused)
                ValueRow("When a new app connects") {
                    Picker("When a new app connects", selection: $mode) {
                        ForEach(OperationMode.allCases, id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                RowSwitch("Turn it on now", isOn: $active)
            }
            networkCard
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create Profile") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
        }
        .onAppear { nameFocused = true }
    }
    private var networkCard: some View {
        CardSection("Turns On by Itself on These Networks") {
            ForEach(networks, id: \.self) { ssid in
                HStack {
                    Label {
                        Text(verbatim: ssid).lineLimit(1)
                    } icon: {
                        Image(systemName: "wifi").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Motion.run(.standard) { networks.removeAll { $0 == ssid } }
                    } label: {
                        Image(systemName: "minus.circle")
                    }.buttonStyle(.borderless).named(tr("Remove Network"), for: ssid)
                }
            }
            HStack {
                TextField("Name of a Wi-Fi network", text: $newSSID).accessibilityLabel("Name of a Wi-Fi network").textFieldStyle(.roundedBorder).onSubmit(
                    addSSID)
                Button("Add", action: addSSID).accessibilityLabel("Add Network").disabled(newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !settingsStore.settings.profiles.automaticSwitching {
                HStack {
                    Text("Switching with the network is off.").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Turn On") { Motion.run(.standard) { settingsStore.settings.profiles.automaticSwitching = true } }.controlSize(.small)
                        .disabled(settingsStore.editingLocked)
                }
            }
        }
    }
    private func addSSID() {
        let s = newSSID.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        if !networks.contains(s) { Motion.run(.standard) { networks.append(s) } }
        newSSID = ""
    }
    private func create() {
        do {
            // Turning it on belongs to the same step, so that Undo does not leave a profile that is gone switched on.
            let profile = try history.perform(tr("New Profile")) {
                let profile = try profiles.create(name: name, mode: mode, networks: networks.map { NetworkMatch(wifiSSID: $0) })
                if active { controls.activateProfile(profile.id) }
                return profile
            }
            onCreated(profile)
            dismiss()
        } catch { self.error = errorText(error) }
    }
}
