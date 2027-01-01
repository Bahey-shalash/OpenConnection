import SwiftUI
import PolicyCore
import PolicyWire

/// One list on the Blocking page: its name and state, what can be done with it, and what the last command said.
struct BlockingListRow: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    let group: RuleGroup
    var open: (MainDestination) -> Void
    let commands: SubscriptionCommands
    let imported: (list: String?, outcome: CommandOutcome)?
    @Binding var importingInto: String?
    private let changes: BlockingChanges
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isRemoving = false
    @State private var memory = RowMemory()
    @FocusState private var nameFocused: Bool

    init(
        changes: BlockingChanges, group: RuleGroup, open: @escaping (MainDestination) -> Void, commands: SubscriptionCommands,
        imported: (list: String?, outcome: CommandOutcome)?, importingInto: Binding<String?>
    ) {
        self.changes = changes
        self.group = group
        self.open = open
        self.commands = commands
        self.imported = imported
        _importingInto = importingInto
    }
    private var g: RuleGroup { group }
    private var sub: SubscriptionInfo? { mirror.subscription(forGroup: group.id) }
    private var key: String { sub?.descriptor.id ?? group.id }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                names
                Spacer(minLength: 8)
                controls
            }
            if let outcome = commands.results[key], !outcome.repeats(sub?.shownError) { OutcomeLine(outcome: outcome) }
            if let imported, imported.list == g.id { OutcomeLine(outcome: imported.outcome) }
        }
        .contentShape(Rectangle())
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
        .confirmationDialog(Text(verbatim: tr("Remove %@?", shortName)), isPresented: $isRemoving, titleVisibility: .visible) {
            removal
        } message: {
            Text(verbatim: sub.map(ListRemovalChoices.message) ?? tr("Undo cannot bring this list back."))
        }
    }
    private var names: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isRenaming {
                nameField
            } else {
                Text(verbatim: shortName).fontWeight(.medium).foregroundStyle(g.enabled ? .primary : .secondary).lineLimit(1).help(shortName)
            }
            if let problem = sub?.shownError {
                Text(verbatim: tr("Could not update: %@", problem)).font(.callout).foregroundStyle(Theme.deny).lineLimit(2)
            } else {
                Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if !about.isEmpty {
                    Text(verbatim: about).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(Text(verbatim: about))
                }
            }
        }
        .accessibilityElement(children: isRenaming ? .contain : .combine)
    }
    @ViewBuilder private var controls: some View {
        if commands.isBusy(key) {
            ProgressView().controlSize(.small)
        } else if let sub, sub.lastError != nil {
            Button("Try Again") { update(sub) }.controlSize(.small).disabled(locked).named(tr("Try Again"), for: shortName)
        }
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(Text(verbatim: tr("More for %@", shortName)))
        NamedSwitch(
            shortName,
            isOn: Binding(
                get: { g.enabled },
                set: { on in changes.act(on ? tr("Turn On List") : tr("Turn Off List")) { try repository.setGroupEnabled(on, groupID: g.id) } })
        )
        .controlSize(.small).disabled(locked)
    }
    @ViewBuilder private var actions: some View {
        Button("Show Entries") { open(.rules(.blocklist(g.id))) }
        if let sub {
            Button(sub.lastError == nil ? tr("Update Now") : tr("Try Again")) { update(sub) }.disabled(locked || commands.isBusy(sub.descriptor.id))
        } else if repository.groupMetadata[g.id]?.builtInID == nil {
            Button("Import List File…") { importingInto = g.id }.disabled(locked)
        }
        if repository.groupMetadata[g.id]?.builtInID == nil {
            Button("Rename") {
                newName = shortName
                isRenaming = true
            }.disabled(locked)
        }
        Button(needsAsking ? tr("Remove…") : tr("Remove"), role: .destructive) { if needsAsking { isRemoving = true } else { remove() } }.disabled(locked)
        if !repository.profiles.isEmpty {
            Section("Applies In") {
                ForEach(repository.shownProfiles, id: \.id) { p in
                    Toggle(
                        p.name,
                        isOn: Binding(
                            get: { repository.group(g.id, appliesIn: p.id) },
                            set: { on in changes.act(tr("Change List")) { try repository.setGroup(g.id, disabled: !on, inProfile: p.id) } })
                    ).disabled(locked)
                }
            }
        }
    }
    /// The name, changed in its place: Return and leaving the field keep it, Escape does not.
    private var nameField: some View {
        TextField("Name", text: $newName).labelsHidden().accessibilityLabel("Name").textFieldStyle(.roundedBorder).frame(maxWidth: 260).focused($nameFocused)
            .onSubmit(rename).onExitCommand { isRenaming = false }
            .onChange(of: nameFocused) { _, focused in if !focused { rename() } }
            .onAppear { nameFocused = true }
    }
    private func rename() {
        guard isRenaming else { return }
        isRenaming = false
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != shortName else { return }
        let details = repository.groupMetadata[g.id]?.details ?? ""
        changes.act(tr("Rename List")) { try repository.renameGroup(g.id, name: name, details: details) }
    }

    // MARK: removing

    /// A list from the web may leave its entries behind, and one that Undo cannot bring back whole goes only after a question.
    private var needsAsking: Bool {
        sub != nil || BlocklistChanges.noWayBack(g.id, repository: repository, mirror: mirror) != nil
    }
    @ViewBuilder private var removal: some View {
        if let sub {
            ListRemovalChoices(info: sub) { remove(sub, deleteRules: $0) }
        } else {
            Button("Remove Blocklist", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        }
    }
    private func remove() {
        changes.act(tr("Remove Blocklist"), saying: tr("%@ removed", shortName)) { try repository.deleteGroup(g.id, deleteRules: true) }
    }
    private func remove(_ sub: SubscriptionInfo, deleteRules: Bool) {
        Task { await commands.run(sub.descriptor.id) { try await mirror.removeSubscription(sub, deleteRules: deleteRules) } }
    }
    private func update(_ sub: SubscriptionInfo) {
        Task { await commands.update(sub.descriptor.id) { try await mirror.updateSubscription(sub, force: false) } }
    }
    private var isThere: Bool { repository.groups.contains { $0.id == g.id } }
    private var shortName: String { memory.text("name", isThere: isThere) { repository.shortName(ofBlocklist: g.id) } }
    private var about: String { memory.text("about", isThere: isThere) { BuiltInBlocklists.shownDetails(repository.groupMetadata[g.id]) } }
    private var detail: String { memory.text("detail", isThere: isThere) { facts } }
    private var facts: String {
        let sites = repository.rules(inGroup: g.id).count + (mirror.partialBlocklists[g.id] ?? 0)
        var parts = [BlocklistFacts.sizeText(sites: sites, isPaused: mirror.pausedLists.contains(g.id))]
        if let updated = sub?.lastSuccess { parts.append(tr("updated %@", updated.formatted(.relative(presentation: .named)))) }
        let off = (g.disabledInProfiles ?? []).compactMap { id in repository.profiles.first { $0.id == id }?.name }
        if !off.isEmpty { parts.append(tr("off in %@", off.joined(separator: ", "))) }
        return parts.joined(separator: " · ")
    }
}

/// What a command said, where it was started.
struct OutcomeLine: View {
    let outcome: CommandOutcome
    var body: some View {
        if outcome.failed {
            ProblemText(outcome.text)
        } else {
            Label {
                Text(verbatim: outcome.text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.allow)
            }
            .font(.callout).transition(.card).spoken(outcome.text)
        }
    }
}
