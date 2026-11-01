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
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
            Text(verbatim: title).font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }
}

struct GroupInspector: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    let groupID: String
    @Binding var error: String?
    @State private var name = ""
    @State private var details = ""
    @State private var importStrategy: RuleImportStrategy?
    @State private var confirmDelete = false
    private var enabled: Bool { repository.groups.first { $0.id == groupID }?.enabled ?? false }

    var body: some View {
        Form {
            Section {
                GroupInspectorTitle(title: repository.groupName(groupID), symbol: "folder", tint: .teal)
                if let d = repository.groupMetadata[groupID]?.details, !d.isEmpty {
                    Text(verbatim: d).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Rules in this group switch on and off together.").foregroundStyle(.secondary)
                }
            }
            Section("Group") {
                TextField("Group name", text: $name).onSubmit(commit)
                TextField("Description", text: $details, axis: .vertical).lineLimit(2...5).onSubmit(commit)
                Toggle(
                    "Active",
                    isOn: Binding(
                        get: { enabled },
                        set: { on in
                            do {
                                try repository.setGroupEnabled(on, groupID: groupID)
                                simulation.refresh()
                            } catch { self.error = String(describing: error) }
                        }))
                if name != repository.groupName(groupID) || details != (repository.groupMetadata[groupID]?.details ?? "") {
                    Button("Save Changes", action: commit).buttonStyle(.borderedProminent).disabled(settingsStore.editingLocked)
                }
                SubscriptionStatusLine(groupID: groupID)
            }
            ProfileApplicability(groupID: groupID, error: $error)
            Section("Rules") {
                Menu("Import Rules…") {
                    Button("Merge, prefer existing") { importStrategy = .retainExisting }
                    Button("Merge, prefer imported") { importStrategy = .preferImported }
                    Button("Replace existing rules") { importStrategy = .replaceGroup }
                }
                Button("Export Rules…") { export() }
                Button("Delete Group…", role: .destructive) { confirmDelete = true }.disabled(settingsStore.editingLocked)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load).onChange(of: groupID) { load() }
        .fileImporter(isPresented: Binding(get: { importStrategy != nil }, set: { if !$0 { importStrategy = nil } }), allowedContentTypes: [.json]) { result in
            guard let strategy = importStrategy else { return }
            importStrategy = nil
            do {
                guard case .success(let url) = result else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let rules = try decoder.decode([Rule].self, from: Data(contentsOf: url))
                try repository.importRules(rules, intoGroup: groupID, strategy: strategy)
                simulation.refresh()
            } catch { self.error = "Import failed: \(error)" }
        }
        .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Group and Its Rules", role: .destructive) { remove(deleteRules: true) }
            Button("Delete Group, Keep Rules Disabled") { remove(deleteRules: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Kept rules leave the group, are disabled and wait in Unapproved.")
        }
    }
    private func load() {
        name = repository.groupName(groupID)
        details = repository.groupMetadata[groupID]?.details ?? ""
    }
    private func commit() {
        do { try repository.renameGroup(groupID, name: name, details: details) } catch {
            self.error = String(describing: error)
            load()
        }
    }
    private func remove(deleteRules: Bool) {
        do {
            try repository.deleteGroup(groupID, deleteRules: deleteRules)
            simulation.refresh()
        } catch { self.error = String(describing: error) }
    }
    private func export() {
        do {
            let data = try repository.exportRules(inGroup: groupID)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(name).json"
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url { try data.write(to: url, options: .atomic) }
        } catch { self.error = String(describing: error) }
    }
}

/// "Applies in profiles": one switch per profile. A list or group applies in every profile unless a profile switches it off,
/// so Work can let Microsoft telemetry through while Home keeps blocking it.
private struct ProfileApplicability: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    let groupID: String
    @Binding var error: String?
    private var group: RuleGroup? { repository.groups.first { $0.id == groupID } }
    var body: some View {
        Section("Applies in profiles") {
            if repository.profiles.isEmpty {
                Text("There are no profiles yet, so this applies everywhere. Create a profile to let it through in one situation only.").font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(repository.profiles, id: \.id) { p in
                    let off = group?.disabledInProfiles?.contains(p.id) ?? false
                    Toggle(
                        isOn: Binding(
                            get: { !off },
                            set: { on in
                                do {
                                    try repository.setGroup(groupID, disabled: !on, inProfile: p.id)
                                    simulation.refresh()
                                } catch { self.error = String(describing: error) }
                            })
                    ) {
                        HStack(spacing: 6) {
                            Image(systemName: repository.activeProfileID == p.id ? "person.crop.square.fill" : "person.crop.square").foregroundStyle(.indigo)
                                .accessibilityHidden(true)
                            Text(verbatim: p.name)
                            if repository.activeProfileID == p.id { PillBadge(text: tr("active now"), tint: .indigo) }
                            Spacer(minLength: 0)
                            Text(verbatim: repository.group(groupID, appliesIn: p.id) ? tr("applies") : tr("let through")).font(.caption).foregroundStyle(
                                .secondary)
                        }
                    }.toggleStyle(.switch).disabled(settingsStore.editingLocked || group?.enabled != true)
                }
                Text(
                    group?.enabled == true
                        ? "Switch a profile off to let this through while that profile is active. It keeps applying in every other profile."
                        : "Switched off everywhere. Turn it on above to choose per profile."
                ).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct BlocklistInspector: View {
    @Environment(ListDownloader.self) private var lists
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    let groupID: String
    @Binding var error: String?
    let importing: () -> Void
    @State private var updating = false
    @State private var confirmDelete = false
    private var meta: GroupMetadata? { repository.groupMetadata[groupID] }
    private var enabled: Bool { repository.groups.first { $0.id == groupID }?.enabled ?? false }
    private var builtIn: BuiltInBlocklist? { meta?.builtInID.flatMap { id in BuiltInBlocklists.catalogue.first { $0.id == id } } }
    private var kindText: String {
        if let b = builtIn { return tr("Built-in list") + " · blocklists/" + b.id + ".txt" }
        switch meta?.kind ?? .local {
        case .subscribed: return tr("Online list, updates automatically")
        case .imported: return tr("Imported list")
        case .builtIn: return tr("Built-in list")
        case .local: return tr("Your own list")
        }
    }

    var body: some View {
        let entries = repository.rules(inGroup: groupID)
        Form {
            Section {
                GroupInspectorTitle(
                    title: builtIn.map { tr($0.name) } ?? repository.groupName(groupID), symbol: builtIn != nil ? "eye.slash" : "hand.raised", tint: .red)
                Label {
                    Text(verbatim: kindText).textSelection(.enabled)
                } icon: {
                    Image(systemName: builtIn != nil ? "shippingbox" : meta?.subscriptionURL != nil ? "arrow.down.circle" : "doc.text")
                }.font(.callout).foregroundStyle(.secondary)
                if let d = meta?.details, !d.isEmpty { Text(verbatim: d).foregroundStyle(.secondary) }
                Text("Blocklist entries only deny. Override one with a higher-priority allow rule.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Blocking") {
                Toggle(
                    isOn: Binding(
                        get: { enabled },
                        set: { on in
                            do {
                                try repository.setGroupEnabled(on, groupID: groupID)
                                simulation.refresh()
                            } catch { self.error = String(describing: error) }
                        })
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(enabled ? "On: these servers are denied" : "Off: this list is ignored").font(.headline)
                        Text(
                            enabled
                                ? "\(entries.count.formatted()) entries are denied in every profile, except those below that switch it off."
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
                Button("Remove…", role: .destructive) { confirmDelete = true }.disabled(settingsStore.editingLocked)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Remove \(repository.groupName(groupID))?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove Blocklist", role: .destructive) {
                do {
                    try repository.deleteGroup(groupID, deleteRules: true)
                    simulation.refresh()
                } catch { self.error = String(describing: error) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes its \(repository.rules(inGroup: groupID).count) entries.")
        }
    }

    private func reload(_ item: BuiltInBlocklist) {
        do {
            try repository.installBuiltIn(item)
            simulation.refresh()
        } catch { self.error = String(describing: error) }
    }

    private func facts(_ entries: [Rule]) -> [(String, String)] {
        var out: [(String, String)] = []
        if let url = meta?.subscriptionURL { out.append((tr("URL"), url)) }
        if let b = builtIn { out.append((tr("File"), "blocklists/" + b.id + ".txt")) }
        out.append(
            (
                tr("Total"),
                mirror.partialBlocklists[groupID].map {
                    "\(entries.count + $0) " + tr("entries") + " (" + tr("not loaded: the service reply was too large") + ")"
                } ?? "\(entries.count.formatted()) " + tr("entries")
            ))
        out.append((tr("Disabled"), "\(entries.filter { $0.enabled == false }.count.formatted()) " + tr("entries")))
        out.append((tr("Unapproved"), "\(entries.filter { !repository.metadata(for: $0.id).approved }.count.formatted()) " + tr("entries")))
        out.append((tr("Checked"), meta?.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("never")))
        let used = entries.reduce(0) { $0 + repository.metadata(for: $1.id).useCount }
        out.append((tr("Used"), "\(used.formatted())×"))
        if let last = entries.compactMap({ repository.metadata(for: $0.id).lastUsedAt }).max() {
            out.append((tr("Last"), last.formatted(date: .abbreviated, time: .shortened)))
        }
        return out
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
            } catch { self.error = String(describing: error) }
            return
        }
        guard let text = meta?.subscriptionURL else { return }
        updating = true
        defer { updating = false }
        do {
            let url = try BlocklistParser.validateSubscriptionURL(text)
            let data = try await lists.fetch(url: url)
            _ = try repository.importBlocklist(data, name: repository.groupName(groupID), into: groupID, subscriptionURL: text)
            simulation.refresh()
        } catch {
            repository.updateGroupMetadata(groupID) {
                $0.lastChecked = repository.now
                $0.lastError = String(describing: error)
            }
        }
    }
}

struct ProfileInspector: View {
    @Environment(ProfileController.self) private var profiles
    @Environment(QuickControls.self) private var controls
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    let profileID: String
    @Binding var error: String?
    @State private var name = ""
    @State private var newSSID = ""
    @State private var newVPN = ""
    @State private var confirmDelete = false
    private var profile: Profile? { repository.profiles.first { $0.id == profileID } }

    var body: some View {
        if let profile {
            Form {
                Section {
                    GroupInspectorTitle(title: profile.name, symbol: "person.crop.square", tint: .indigo)
                    Text("Rules that apply only while this profile is active.").foregroundStyle(.secondary)
                }
                Section("Profile") {
                    TextField("Profile name", text: $name).onSubmit { run { try profiles.rename(profileID, to: name) } }
                    Toggle(
                        "Active", isOn: Binding(get: { repository.activeProfileID == profileID }, set: { on in controls.activateProfile(on ? profileID : nil) })
                    )
                    Picker("When activated", selection: Binding(get: { profile.mode }, set: { m in run { try profiles.setMode(m, for: profileID) } })) {
                        ForEach([OperationMode.interactive, .silentAllow, .silentDeny], id: \.self) { Text("Switch to \($0.title)").tag($0) }
                    }
                }
                Section("Networks that activate this profile automatically") {
                    if profile.networks.isEmpty { Text("No networks assigned.").foregroundStyle(.secondary) }
                    ForEach(Array(profile.networks.enumerated()), id: \.offset) { i, n in
                        HStack {
                            Image(systemName: n.vpnRemoteHostname != nil ? "lock.shield" : "wifi").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(
                                [
                                    n.wifiSSID.map { "Wi-Fi \($0)" }, n.vpnRemoteHostname.map { "VPN \($0)" }, n.interfaceName.map { "Interface \($0)" },
                                    n.networkFingerprint.map { "Network \($0.prefix(8))…" }
                                ].compactMap { $0 }.joined(separator: ", ")
                            ).lineLimit(2)
                            Spacer()
                            Button {
                                run { try profiles.removeNetwork(at: i, from: profileID) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).accessibilityLabel("Remove network")
                        }
                    }
                    HStack {
                        TextField("Wi-Fi name", text: $newSSID)
                        Button("Add Wi-Fi") {
                            run {
                                try profiles.addNetwork(NetworkMatch(wifiSSID: newSSID.trimmingCharacters(in: .whitespaces)), to: profileID)
                                newSSID = ""
                            }
                        }.disabled(newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    HStack {
                        TextField("VPN server", text: $newVPN)
                        Button("Add VPN") {
                            run {
                                try profiles.addNetwork(NetworkMatch(vpnRemoteHostname: newVPN.trimmingCharacters(in: .whitespaces)), to: profileID)
                                newVPN = ""
                            }
                        }.disabled(newVPN.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text("Automatic switching needs Location Services for Wi-Fi names and is controlled in Settings under Profiles.").font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section { Button("Delete Profile…", role: .destructive) { confirmDelete = true }.disabled(settingsStore.editingLocked) }
            }
            .formStyle(.grouped)
            .onAppear { name = profile.name }.onChange(of: profileID) { name = repository.profiles.first { $0.id == profileID }?.name ?? "" }
            .confirmationDialog("Delete \(profile.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Profile and Its Rules", role: .destructive) {
                    run {
                        try repository.deleteProfile(profileID, deleteRules: true)
                        simulation.refresh()
                    }
                }
                Button("Delete Profile, Keep Rules Disabled") {
                    run {
                        try repository.deleteProfile(profileID, deleteRules: false)
                        simulation.refresh()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
    private func run(_ work: () throws -> Void) { do { try work() } catch { self.error = String(describing: error) } }
}

// MARK: creation sheets

/// Tinted symbol tile at the top of a creation sheet.
private struct SheetTile: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
    }
}

struct NewGroupSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var details = ""
    @State private var active = true
    @State private var error: String?
    var onCreated: (RuleGroup) -> Void
    private var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SheetTile(symbol: "folder", tint: .teal)
                TextField("Group name", text: $name, prompt: Text("Untitled Rule Group")).textFieldStyle(.roundedBorder).font(.title3)
            }
            Text("Description").font(.headline)
            TextEditor(text: $details).font(.body).frame(height: 90).padding(4)
                .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 6)).overlay(
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Divider()
            HStack {
                Toggle("Active", isOn: $active)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Group") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(20).frame(width: 420)
    }
    private func create() {
        do {
            let group = try repository.addGroup(name: name, details: details)
            if !active { try? repository.setGroupEnabled(false, groupID: group.id) }
            onCreated(group)
            dismiss()
        } catch { self.error = String(describing: error) }
    }
}

struct NewBlocklistSheet: View {
    @Environment(ListDownloader.self) private var lists
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SheetTile(symbol: "hand.raised", tint: .red)
                Text("New Blocklist").font(.title3.weight(.semibold))
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Name:").gridColumnAlignment(.trailing)
                    TextField("Name", text: $name).labelsHidden()
                }
                GridRow {
                    Text("Address:")
                    TextField("List address (https)", text: $url).labelsHidden()
                }
            }
            Text("The list is fetched by the networking helper. If it is not connected, the list is created empty and can be filled from a downloaded file.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("The contents of a blocklist come from its publisher and are updated in the background.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "Adding…" : "Add Blocklist") { Task { await add() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                    busy || name.trimmingCharacters(in: .whitespaces).isEmpty || url.isEmpty)
            }
        }.padding(20).frame(width: 460)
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
            } catch { self.error = String(describing: error) }
            return
        }
        do {
            let valid = try BlocklistParser.validateSubscriptionURL(url.trimmingCharacters(in: .whitespaces))
            let group = try repository.addGroup(name: name, kind: .subscribed, isBlocklist: true, subscriptionURL: valid.absoluteString)
            do {
                // Without a downloader the list stays empty, to be filled from a file; no download is tried.
                if lists.canDownloadLocally {
                    let data = try await lists.fetch(url: valid)
                    _ = try repository.importBlocklist(data, name: name, into: group.id, subscriptionURL: valid.absoluteString)
                }
            } catch {
                repository.updateGroupMetadata(group.id) {
                    $0.lastChecked = repository.now
                    $0.lastError = String(describing: error)
                }
            }
            onCreated(group)
            dismiss()
        } catch { self.error = String(describing: error) }
    }
}

struct NewProfileSheet: View {
    @Environment(Navigator.self) private var navigator
    @Environment(ProfileController.self) private var profiles
    @Environment(QuickControls.self) private var controls
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var mode: OperationMode = .interactive
    @State private var active = false
    @State private var networks: [String] = []
    @State private var newSSID = ""
    @State private var error: String?
    var onCreated: (Profile) -> Void
    private var valid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SheetTile(symbol: "person.crop.square", tint: .indigo)
                TextField("Profile name", text: $name, prompt: Text("Untitled Profile")).textFieldStyle(.roundedBorder).font(.title3)
            }
            Text("Activate this profile automatically when joining one of these Wi-Fi networks:").font(.callout)
            VStack(spacing: 0) {
                if networks.isEmpty {
                    VStack(spacing: 8) {
                        Text("No networks assigned. Automatic switching needs Location Services for Wi-Fi names and is controlled in Settings under Profiles.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout)
                        Button("Open Settings") {
                            navigator.showSettings(.profiles)
                        }
                    }.padding(12).frame(maxWidth: .infinity, minHeight: 96)
                } else {
                    ForEach(Array(networks.enumerated()), id: \.offset) { i, ssid in
                        HStack {
                            Image(systemName: "wifi").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(verbatim: ssid).lineLimit(1)
                            Spacer()
                            Button {
                                networks.remove(at: i)
                            } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).accessibilityLabel("Remove network")
                        }.padding(.horizontal, 10).padding(.vertical, 5)
                    }
                }
                Divider()
                HStack {
                    TextField("Wi-Fi name", text: $newSSID).onSubmit(addSSID)
                    Button("Add Wi-Fi", action: addSSID).disabled(newSSID.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(8)
            }
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 8))
            Picker("Operation mode when active", selection: $mode) {
                ForEach([OperationMode.interactive, .silentAllow, .silentDeny], id: \.self) { Text($0.title).tag($0) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Divider()
            HStack {
                Toggle("Active", isOn: $active)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Profile") { create() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(20).frame(width: 460)
    }
    private func addSSID() {
        let s = newSSID.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        if !networks.contains(s) { networks.append(s) }
        newSSID = ""
    }
    private func create() {
        do {
            let profile = try profiles.create(name: name, mode: mode, networks: networks.map { NetworkMatch(wifiSSID: $0) })
            if active { controls.activateProfile(profile.id) }
            onCreated(profile)
            dismiss()
        } catch { self.error = String(describing: error) }
    }
}
