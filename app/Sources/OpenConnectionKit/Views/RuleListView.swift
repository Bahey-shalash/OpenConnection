import SwiftUI
import PolicyCore

extension RulesScreenModel {
    /// The selection of a list, over the rows already made: making them again for every look would be slow in a long list.
    func selectionBinding(_ item: RuleSidebarItem, list: [RuleRow]) -> Binding<Set<String>> {
        Binding(get: { self.selection(item, list: list) }, set: { self.select($0, in: item) })
    }
}

/// The rules of a list, with the sort and the actions over them.
struct RuleListView<Empty: View>: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(SettingsStore.self) private var settingsStore
    let actions: RuleActions
    let list: [RuleRow]
    let selection: Set<String>
    /// Takes what is dropped from elsewhere.
    let drop: ([Carried]) -> Void
    @ViewBuilder let empty: Empty
    private var item: RuleSidebarItem { actions.item }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        VStack(spacing: 0) {
            RuleListHeader(actions: actions, list: list, selection: selection)
            ScrollViewReader { scroll in
                rows
                    .onChange(of: screen.scrollTarget, initial: true) { _, target in
                        guard let target else { return }
                        scroll.scrollTo(target)
                        screen.scrollTarget = nil
                    }
                    .motion(.standard, value: list.map(\.id))
            }
            .overlay { if list.isEmpty { empty } }
            .takes("Make a Rule", accepting: [.site, .app, .file], own: .rule, isOff: locked, drop)
        }
    }
    private var rows: some View {
        List(selection: screen.selectionBinding(item, list: list)) {
            ForEach(RuleEntry.entries(list, sort: screen.query(item).sort, item: item)) { e in
                RuleLine(
                    row: e.row, showProcess: e.showProcess, locked: locked || item == .suggestion(.expiredTemporary),
                    unsaved: screen.hasDraft(e.row.id), showGroup: item != .group(e.row.rule.groupID ?? ""),
                    dateText: screen.dateText(e.row, item: item), dateName: item == .recentlyUsed ? tr("Last used") : tr("Modified"),
                    onToggle: { actions.setEnabled($0, [e.row.id]) }
                )
                .rowCarries(from: .rule) { screen.carried(e.row, selection: selection, list: list) }
            }
        }
        .listStyle(.plain)
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty { RuleActionsMenu(actions: actions, ids: ids, list: list) }
        } primaryAction: { _ in
            screen.openEditor()
        }
        .onDeleteCommand { if !locked { actions.delete(selection) } }
        .onKeyPress(.space) { toggleSelected() }
        .onExitCommand { screen.search = "" }
        .onCopyCommand { screen.copied(selection, list: list).map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
    }
    private func toggleSelected() -> KeyPress.Result {
        guard !selection.isEmpty, !locked, item != .suggestion(.expiredTemporary) else { return .ignored }
        // Off only when all of them are on, as a checkbox over several does.
        actions.setEnabled(list.contains { selection.contains($0.id) && $0.rule.enabled == false }, selection)
        return .handled
    }
}

private struct RuleListHeader: View {
    @Environment(RulesScreenModel.self) private var screen
    let actions: RuleActions
    let list: [RuleRow]
    let selection: Set<String>

    var body: some View {
        HStack(spacing: 8) {
            sortMenu
            // The heads of columns. A rule says these things by itself.
            Group {
                Image(systemName: "person").frame(width: 20).help("User")
                Image(systemName: "circle.dotted").frame(width: 18).help("Status")
                Image(systemName: "checkmark").frame(width: 20).help("Enabled")
                Text("Rule")
            }.accessibilityHidden(true)
            Spacer()
            Menu {
                RuleActionsMenu(actions: actions, ids: selection, list: list)
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(selection.isEmpty)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt5)
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt7))
    }
    private var sortMenu: some View {
        let item = actions.item
        let current = screen.query(item).sort
        let dated = item.isDateOrdered
        let sort = Binding(
            get: { current },
            set: { picked in
                var query = screen.query(item)
                query.sort = picked
                screen.setQuery(query, for: item)
            })
        return Menu {
            // A picker, so that the menu marks its own choice and VoiceOver says which one it is.
            Picker("Sort rules", selection: sort) { ForEach(RuleSort.allCases) { Text(verbatim: $0.title(dateOrdered: dated)).tag($0) } }
                .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(verbatim: tr("Sort: %@", current.title(dateOrdered: dated))).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize().frame(minWidth: 150, alignment: .leading).help("Sort rules")
    }
}
