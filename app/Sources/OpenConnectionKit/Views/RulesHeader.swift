import SwiftUI
import PolicyCore

/// A group, a blocklist or a profile: its name, its switch and the way to its settings.
struct RulesScopeHeader: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(SettingsStore.self) private var settingsStore
    let actions: RuleActions
    let importing: () -> Void
    private var item: RuleSidebarItem { actions.item }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: screen.title(item)).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
            RulesScopeSwitch(actions: actions)
            Spacer()
            if item.isBlocklist {
                Button(action: importing) {
                    Label("Import List File…", systemImage: "square.and.arrow.down")
                }.disabled(settingsStore.editingLocked).help("Add entries from a text file with one site per line")
            }
            if item != .profile(nil) {
                Button("Edit") {
                    Motion.run(.standard) {
                        screen.select([], in: item)
                        screen.showsInspector = true
                    }
                }.named(tr("Edit"), for: screen.title(item))
            }
        }
    }
}

private struct RulesScopeSwitch: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(QuickControls.self) private var controls
    let actions: RuleActions

    var body: some View {
        switch actions.item {
        case .group(let id), .blocklist(let id):
            if let group = repository.groups.first(where: { $0.id == id }) {
                Toggle("Active", isOn: Binding(get: { group.enabled }, set: { actions.setGroup(id, on: $0) })).toggleStyle(.switch).controlSize(.small)
                    .labelsHidden().disabled(settingsStore.editingLocked)
                    .named(tr("Active"), for: repository.groupName(id))
            }
        case .profile(let id?):
            Toggle("Active", isOn: Binding(get: { repository.activeProfileID == id }, set: { controls.activateProfile($0 ? id : nil) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(!settingsStore.settings.security.allowProfileSwitching)
                .named(tr("Active"), for: repository.profiles.first { $0.id == id }?.name ?? "")
        default: EmptyView()
        }
    }
}

/// The row of controls over a list: which changes or entries it shows, and what can be done to many rules at once.
struct RulesControlBar: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(SettingsStore.self) private var settingsStore
    let actions: RuleActions
    let list: [RuleRow]
    let selection: Set<String>
    private var item: RuleSidebarItem { actions.item }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        @Bindable var screen = screen
        HStack(spacing: 8) {
            if item == .recentChanges {
                Picker("Show", selection: $screen.changeKind) {
                    Text("All").tag(RecentChangeKind.all)
                    Text("Added").tag(RecentChangeKind.added)
                    Text("Modified").tag(RecentChangeKind.modified)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
            }
            if item.isBlocklist { entryPicker }
            if item == .unapproved && !list.isEmpty {
                Button("Approve and Select Next") { actions.approveAndNext(selection, list) }.disabled(selection.isEmpty)
                Button("Approve All") { actions.approve(Set(list.map(\.id))) }
            }
            if case .maintenance(let kind) = item { maintenanceBar(kind) }
            if case .suggestion(let kind) = item { suggestionBar(kind) }
            if item == .temporary && !list.isEmpty {
                let ids = RulesScreenModel.targets(selection: selection, list: list)
                Button(tr("Make %lld Rules Permanent", count: ids.count)) { actions.makePermanent(ids) }.disabled(locked)
            }
            Spacer(minLength: 0)
        }.controlSize(.small)
    }
    private var entryPicker: some View {
        let screen = screen
        let item = item
        let filter = Binding(
            get: { screen.query(item).entryFilter },
            set: { value in
                var query = screen.query(item)
                query.entryFilter = value
                screen.setQuery(query, for: item)
            })
        return Picker("Entries", selection: filter) { ForEach(EntryFilter.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: 360)
    }
    @ViewBuilder private func maintenanceBar(_ kind: MaintenanceKind) -> some View {
        if kind == .unused {
            @Bindable var screen = screen
            Picker("Unused for", selection: $screen.unusedPeriod) { ForEach(UnusedPeriod.allCases) { Text($0.title).tag($0) } }.frame(width: 190)
        }
        if !list.isEmpty && kind != .noIdentityCheck {
            Button(tr("Delete %lld Rules", count: list.count), role: .destructive) { actions.delete(Set(list.map(\.id))) }.disabled(locked)
        }
    }
    @ViewBuilder private func suggestionBar(_ kind: SuggestionKind) -> some View {
        let ids = RulesScreenModel.targets(selection: selection, list: list)
        Button(tr("Make %lld Rules Permanent", count: ids.count)) {
            if kind == .expiredTemporary { actions.makeExpiredPermanent(ids) } else { actions.makePermanent(ids) }
        }.disabled(locked)
        if kind == .expiredTemporary {
            Button(tr("Dismiss %lld Rules", count: ids.count)) { actions.dismiss(Set(ids)) }
        } else {
            Button(tr("Delete %lld Rules", count: ids.count), role: .destructive) { actions.delete(Set(ids)) }.disabled(locked)
        }
    }
}

/// What the person should know before they look at the list.
struct RulesNotices: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(QuickControls.self) private var controls
    @Environment(ConfigurationMirror.self) private var mirror

    var body: some View {
        if settingsStore.editingLocked { Banner(text: "Rule editing is turned off in Security settings.") }
        if !controls.filterEnabled { Banner(text: "The filter is off, so no rule applies.", kind: .problem) }
        if let notice = mirror.status.repairNotice(groupName: repository.groupName) { Banner(text: notice) }
        if let message = mirror.syncMessage { Banner(text: message).spoken(tr(message)) }
    }
}
