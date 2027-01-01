import SwiftUI
import PolicyCore

/// The entries of a blocklist. Rows can be dragged out as sites; sites, links and text dropped on a list the person keeps join it.
struct BlocklistTableView<Empty: View>: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    let actions: RuleActions
    let groupID: String
    let list: RuleRows
    let selection: Set<String>
    @ViewBuilder let empty: Empty
    private var locked: Bool { settingsStore.editingLocked }
    /// The column clicked last, kept for every list and over restarts.
    @AppStorage("blocklistOrder") private var order = BlocklistOrder()
    @State private var sorted = SortedEntries()

    var body: some View {
        ScrollViewReader { scroll in
            table.scrollBounceBehavior(.always).accessibilityLabel("Entries")
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty { RuleActionsMenu(actions: actions, ids: ids, list: list.rows(withIDs: ids)) }
                } primaryAction: { _ in
                    screen.openEditor()
                }
                .onKeyPress(.space) {
                    guard !selection.isEmpty, !locked else { return .ignored }
                    actions.switchOver(selection, in: list.rows(withIDs: selection))
                    return .handled
                }
                .onDeleteCommand { if !locked { actions.delete(selection) } }
                .onExitCommand { screen.search = "" }
                .onChange(of: order, initial: true) { screen.blocklistOrder = order }
                .onChange(of: screen.scrollTarget, initial: true) { _, target in
                    guard let target else { return }
                    scroll.scrollTo(target)
                    screen.scrollTarget = nil
                }
        }
        .alive()
        .replaced(when: list.isEmpty) { empty }
        .takes(
            "Add to This List", accepting: [.site, .file], own: .entry,
            isOff: locked || !BlocklistChanges.takesDrops(groupID, repository: repository, mirror: mirror)
        ) {
            actions.addSites($0, toBlocklist: groupID)
        }
    }
    private var table: some View {
        let shown = sorted.rows(list, by: order)
        return Table(
            of: RuleRow.self, selection: selected,
            sortOrder: Binding(get: { order.comparators }, set: { order = BlocklistOrder($0) })
        ) {
            TableColumn("") { row in BlocklistEntrySwitch(row: row, locked: locked) { actions.setEnabled($0, [row.id]) } }.width(44)
            TableColumn("Site or Address", value: \.endpoint) { row in
                HStack(spacing: 6) {
                    Image(systemName: row.endpointSymbol).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                    Text(verbatim: row.endpoint).lineLimit(1).truncationMode(.middle)
                }.opacity(row.active ? 1 : 0.5).letsRowsBeReused()
            }.width(min: 160, ideal: 320)
            TableColumn("Last used", value: \.usedAt) { row in
                Text(value: row.meta.lastUsedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("never"), of: "Last used").font(.callout)
                    .foregroundStyle(.secondary)
            }.width(min: 100, ideal: 140, max: 180)
            TableColumn("Use count", value: \.uses) { row in
                Text(value: row.meta.useCount > 0 ? "\(row.meta.useCount.formatted())×" : tr("never"), of: "Use count").font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }.width(min: 60, ideal: 80, max: 120)
        } rows: {
            // Over the places, not the rows: a row is made when the table shows it.
            ForEach(shown.places) { place in
                TableRow(shown[place.index]).itemProvider { RowMark.entry.provider(.site(shown.endpoint(at: place.index))) }
            }
        }
    }
    private var selected: Binding<Set<String>> {
        let (screen, item, list) = (screen, actions.item, list)
        return Binding(get: { screen.selection(item, rows: list) }, set: { screen.select($0, in: item) })
    }
}

private struct BlocklistEntrySwitch: View {
    let row: RuleRow
    let locked: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if row.meta.approved {
                Color.clear.frame(width: 7, height: 7)
            } else {
                Circle().fill(.blue).frame(width: 7, height: 7).help("New").accessibilityLabel("New")
            }
            Toggle(row.endpoint, isOn: Binding(get: { row.rule.enabled != false }, set: { onToggle($0) })).labelsHidden().toggleStyle(.checkbox)
                .focusable(false).disabled(locked)
        }
    }
}
