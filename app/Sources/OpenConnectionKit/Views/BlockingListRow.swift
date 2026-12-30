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
            if let outcome = commands.results[key] { OutcomeLine(outcome: outcome) }
            if let imported, imported.list == g.id { OutcomeLine(outcome: imported.outcome) }
        }
        .contentShape(Rectangle())
        .contextMenu { actions }
        .accessibilityElement(children: .contain)
    }
    private var names: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: shortName).fontWeight(.medium).foregroundStyle(g.enabled ? .primary : .secondary).lineLimit(1).help(shortName)
            if let problem = sub?.lastError {
                Text(verbatim: tr("Could not update: %@", problem)).font(.callout).foregroundStyle(Theme.deny).lineLimit(2)
            } else {
                Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                if let about = repository.groupMetadata[g.id]?.details, !about.isEmpty {
                    Text(verbatim: about).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(Text(verbatim: about))
                }
            }
        }
    }
    @ViewBuilder private var controls: some View {
        if commands.isBusy(key) {
            ProgressView().controlSize(.small)
        } else if let sub, sub.lastError != nil {
            Button("Try Again") { update(sub) }.controlSize(.small).disabled(locked)
        }
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(Text(verbatim: tr("More for %@", shortName)))
        Toggle(
            shortName,
            isOn: Binding(
                get: { g.enabled },
                set: { on in changes.act(on ? tr("Turn On List") : tr("Turn Off List")) { try repository.setGroupEnabled(on, groupID: g.id) } })
        )
        .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(locked)
    }
    @ViewBuilder private var actions: some View {
        Button("Show Entries") { open(.rules(.blocklist(g.id))) }
        if let sub {
            Button("Update Now") { update(sub) }.disabled(locked || commands.isBusy(sub.descriptor.id))
        } else if repository.groupMetadata[g.id]?.builtInID == nil {
            Button("Import List File…") { importingInto = g.id }.disabled(locked)
        }
        if !repository.profiles.isEmpty {
            Section("Applies In") {
                ForEach(repository.profiles, id: \.id) { p in
                    Toggle(
                        p.name,
                        isOn: Binding(
                            get: { repository.group(g.id, appliesIn: p.id) },
                            set: { on in changes.act(tr("Change List")) { try repository.setGroup(g.id, disabled: !on, inProfile: p.id) } }))
                }
            }
        }
    }
    private func update(_ sub: SubscriptionInfo) {
        Task { await commands.update(sub.descriptor.id) { try await mirror.updateSubscription(sub, force: false) } }
    }
    /// The list's name without the "Telemetry · " that sorts the built-in ones together elsewhere.
    private var shortName: String {
        let name = repository.groupName(g.id)
        let prefix = tr("Telemetry") + " · "
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }
    private var detail: String {
        var parts = [tr("%lld sites", count: repository.rules(inGroup: g.id).count)]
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
            .font(.callout).transition(.card)
        }
    }
}
