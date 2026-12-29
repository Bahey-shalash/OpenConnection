import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

extension RuleSidebarItem {
    /// Tile color of the item in the sidebar and in the category header.
    var rulesTint: Color {
        switch self {
        case .all: .purple
        case .active: .blue
        case .denied: .red
        case .recentChanges: .orange
        case .recentlyUsed: .yellow
        case .temporary: .green
        case .unapproved: .indigo
        case .group: Theme.Kind.group.tint
        case .blocklist: Theme.Kind.blocklist.tint
        case .profile: Theme.Kind.profile.tint
        case .maintenance(let k):
            switch k {
            case .invalid: .orange
            case .noIdentityCheck, .redundant: .red
            case .unused: .gray
            }
        case .suggestion(let k): k == .alertTimeout ? .blue : .green
        }
    }
}

private func membership<T: Hashable & Sendable>(_ set: Binding<Set<T>>, _ value: T) -> Binding<Bool> {
    let box = set
    return Binding(get: { box.wrappedValue.contains(value) }, set: { on in if on { box.wrappedValue.insert(value) } else { box.wrappedValue.remove(value) } })
}

/// Middle and right panes of the rules window for one sidebar selection.
struct RulesContentView: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    let item: RuleSidebarItem
    /// Inside the Rules section, whose scope bar already names the list: no header card or explanation line.
    var embedded = false
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var changeKind: RecentChangeKind = .all
    @State private var showingNew = false
    @State private var error: String?
    @State private var confirmDelete = false
    @State private var showInspector = false
    @State private var importing: ImportKind?
    @State private var unusedPeriod: UnusedPeriod = .month
    @State private var query: RuleListQuery
    @State private var showFilters = false
    /// Search text asked for from elsewhere ("Show Rules"). The list takes it and clears it.
    @Binding var searchRequest: String?

    enum ImportKind: Identifiable {
        case blocklist, rules
        var id: Int { hashValue }
    }

    init(item: RuleSidebarItem, embedded: Bool = false, searchRequest: Binding<String?>) {
        self.embedded = embedded
        self.item = item
        _searchRequest = searchRequest
        _query = State(initialValue: RuleListQuery(item: item))
    }

    private var isBlocklist: Bool { item.isBlocklist }
    private var dateOrdered: Bool { item.isDateOrdered }
    private var rows: [RuleRow] { screen.rows(item: item, search: search, changeKind: changeKind, unusedPeriod: unusedPeriod, query: query) }
    private var title: String { screen.title(item) }
    private var headerTitle: String { screen.headerTitle(item) }
    private func subtitle(_ count: Int) -> String { item.countText(count) }
    private func takeSearchRequest() {
        if let r = searchRequest {
            search = r
            searchRequest = nil
        }
    }

    var body: some View {
        let list = rows
        // The inspector is a plain column: the system `.inspector` drew its own title-bar glass across the top of this view,
        // which blurred the sort row under the Rules scope bar.
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                if embedded {
                    if isBlocklist {
                        HStack {
                            Text(verbatim: headerTitle).font(.title3.weight(.semibold))
                            Spacer()
                            headerAction
                        }
                    }
                } else {
                    CategoryHeader(title: headerTitle, subtitle: subtitle(list.count), symbol: item.symbol, tint: item.rulesTint)
                        .overlay(alignment: .trailing) { headerAction.padding(.trailing, Theme.Spacing.pt14) }
                    explanationLine
                }
                controlBar(list: list)
                notices
                if isBlocklist { blocklistTable(list) } else { ruleList(list) }
            }
            .padding([.horizontal, .top], Theme.Spacing.pt12)
            if showInspector {
                Divider()
                inspector(list).frame(minWidth: 300, idealWidth: 360, maxWidth: 460).background(.background.secondary)
            }
        }
        .navigationTitle(embedded && !isBlocklist ? tr("Rules") : title)
        .navigationSubtitle(subtitle(list.count))
        .searchable(text: $search, placement: .toolbar, prompt: Text("Search rules"))
        .toolbar { toolbar }
        .sheet(isPresented: $showingNew) {
            RuleEditorView(
                now: repository.now, rule: nil, group: item.groupForNewRule, profile: item.profileForNewRule, style: .sheet,
                onDone: {
                    showingNew = false
                    screen.ruleEdited()
                }
            ).frame(width: 520, height: 640)
        }
        .confirmationDialog("Delete \(selection.count) rules?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                apply {
                    try screen.delete(Array(selection))
                    selection = []
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleted rules cannot be restored. Disable a rule to keep it.")
        }
        .fileImporter(
            isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }), allowedContentTypes: [.json, .plainText, .text, .data]
        ) { result in
            let kind = importing
            importing = nil
            if case .success(let url) = result, kind == .blocklist, case .blocklist(let id) = item {
                apply { try screen.importBlocklist(from: url, into: id) }
            }
        }
        .errorAlert($error)
        .onChange(of: item) { selection = [] }
        // The inspector opens with the first selection, so an empty "Information" column does not take a third of the window.
        .onChange(of: selection) { _, new in if !new.isEmpty, !showInspector { showInspector = true } }
        .onAppear { takeSearchRequest() }
        .onChange(of: searchRequest) { takeSearchRequest() }
        .onChange(of: selection) { screen.selectionChanged(selection) }
    }

    // MARK: toolbar
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if !isBlocklist {
                // One labelled control instead of four unlabelled icon toggles; the scope bar already picks the list.
                Button {
                    showFilters.toggle()
                } label: {
                    Label(
                        query.filter.isActive ? tr("Filtered") : tr("Filter"),
                        systemImage: query.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                    ).labelStyle(.titleAndIcon)
                }
                .help("Show only some rules: allow or deny, incoming, owner, program type, server").popover(isPresented: $showFilters, arrowEdge: .bottom) {
                    filterPopover
                }
                Button {
                    showingNew = true
                } label: {
                    Label("New Rule", systemImage: "plus").labelStyle(.titleAndIcon)
                }.disabled(settingsStore.editingLocked).help("Create a new rule")
            }
            if item == .unapproved || screen.hasUnapproved(selection) {
                Button {
                    repository.approve(ruleIDs: Array(selection))
                } label: {
                    Label("Approve", systemImage: "checkmark.seal")
                }.disabled(selection.isEmpty).help("Approve selected rules")
            }
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }.disabled(selection.isEmpty || settingsStore.editingLocked).help("Delete selected rules")
            Button {
                showInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }.help("Show or hide the inspector")
        }
    }
    private var filterPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Verdict and Direction").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Toggle(isOn: membership($query.filter.verdicts, .allow)) { Label("Allowing rules", systemImage: "checkmark.circle") }
            Toggle(isOn: membership($query.filter.verdicts, .deny)) { Label("Denying rules", systemImage: "xmark.circle") }
            Toggle(isOn: membership($query.filter.directions, .incoming)) { Label("Incoming connections", systemImage: "arrow.down.left.circle") }
            Divider().padding(.vertical, Theme.Spacing.pt2)
            Text("Process Owner").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(RuleOwnerKind.allCases, id: \.self) { k in Toggle(isOn: membership($query.filter.owners, k)) { Label(k.title, systemImage: k.symbol) } }
            Divider().padding(.vertical, Theme.Spacing.pt2)
            Text("Process Type").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(RuleProcessKind.allCases, id: \.self) { k in
                Toggle(isOn: membership($query.filter.processKinds, k)) { Label(k.title, systemImage: k.symbol) }
            }
            Divider().padding(.vertical, Theme.Spacing.pt2)
            Text("Server").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach([DestinationKind.any, .domain, .host, .ip], id: \.self) { k in Toggle(k.title, isOn: membership($query.filter.servers, k)) }
            Divider().padding(.vertical, Theme.Spacing.pt2)
            Button("Reset Filters") { query.filter = RuleFilter() }.disabled(!query.filter.isActive)
        }
        .toggleStyle(.checkbox).padding(Theme.Spacing.pt14).frame(minWidth: 230)
    }

    // MARK: header controls and notices
    /// The visible "+ New Rule" (or, in a blocklist, the import button) on the title card.
    @ViewBuilder private var headerAction: some View {
        switch item {
        case .blocklist:
            Button {
                importing = .blocklist
            } label: {
                Label("Import List File…", systemImage: "square.and.arrow.down")
            }.disabled(settingsStore.editingLocked).help("Add entries from a text file with one server per line")
        case .maintenance, .suggestion: EmptyView()
        default:
            Button {
                showingNew = true
            } label: {
                Label("New Rule", systemImage: "plus")
            }.buttonStyle(.borderedProminent).disabled(settingsStore.editingLocked).help("Create a new rule")
        }
    }
    /// What the selected list shows, in one line under the title.
    private var explanationLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: item.explanation).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }.font(.callout).padding(.horizontal, Theme.Spacing.pt4)
    }

    @ViewBuilder private func controlBar(list: [RuleRow]) -> some View {
        let count = list.count
        if item.hasControls(count: count) {
            HStack(spacing: 8) {
                if item == .recentChanges {
                    Picker("Show", selection: $changeKind) {
                        Text("All").tag(RecentChangeKind.all)
                        Text("Added").tag(RecentChangeKind.added)
                        Text("Modified").tag(RecentChangeKind.modified)
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                }
                if isBlocklist {
                    Picker("Entries", selection: $query.entryFilter) { ForEach(EntryFilter.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                        .labelsHidden().frame(maxWidth: 360)
                }
                if item == .unapproved && count > 0 {
                    Button("Approve and Select Next") { approveAndNext() }.disabled(selection.isEmpty)
                    Button("Approve All") { repository.approve(ruleIDs: list.map(\.id)) }
                }
                if case .maintenance(let kind) = item { maintenanceBar(kind, list: list) }
                if case .suggestion(let kind) = item { suggestionBar(kind, list: list) }
                if item == .temporary && count > 0 {
                    Button("Make Permanent") { apply { try repository.makePermanent(ruleIDs: RulesScreenModel.targets(selection: selection, list: list)) } }
                }
                Spacer(minLength: 0)
            }.controlSize(.small)
        }
    }
    @ViewBuilder private var notices: some View {
        if settingsStore.editingLocked { Banner(text: "Rule editing is turned off in Security settings.") }
        if !controls.filterEnabled { Banner(text: "The filter is off, so no rule applies.", tint: .red) }
        if let notice = mirror.status.repairNotice(groupName: repository.groupName) { Banner(text: notice, tint: .orange) }
        if let message = mirror.syncMessage { Banner(text: message) }
    }

    private func approveAndNext() {
        if let next = screen.approveAndNext(selection: selection, visible: rows) { selection = next }
    }
    @ViewBuilder private func maintenanceBar(_ kind: MaintenanceKind, list: [RuleRow]) -> some View {
        if kind == .unused { Picker("Unused for", selection: $unusedPeriod) { ForEach(UnusedPeriod.allCases) { Text($0.title).tag($0) } }.frame(width: 190) }
        if !list.isEmpty && kind != .noIdentityCheck {
            Button(
                kind == .redundant ? "Delete All Redundant Rules" : kind == .unused ? "Delete All Unused Rules" : "Delete All Invalid Rules", role: .destructive
            ) {
                apply { try screen.delete(list.map(\.id)) }
            }.disabled(settingsStore.editingLocked)
        }
    }
    @ViewBuilder private func suggestionBar(_ kind: SuggestionKind, list: [RuleRow]) -> some View {
        let ids = RulesScreenModel.targets(selection: selection, list: list)
        if kind == .expiredTemporary {
            Button("Make Permanent") {
                apply { try screen.makeExpiredPermanent(ids) }
            }.disabled(settingsStore.editingLocked)
            Button("Dismiss") { for id in ids { repository.dismissExpired(id) } }
        } else {
            Button("Make Permanent") {
                apply { try screen.makeSuggestedPermanent(ids) }
            }.disabled(settingsStore.editingLocked)
            Button("Delete", role: .destructive) {
                apply { try screen.delete(ids) }
            }.disabled(settingsStore.editingLocked)
        }
    }

    // MARK: the list
    private func toggleHandler(_ id: String) -> (Bool) -> Void {
        { on in apply { try screen.setEnabled(on, rule: id) } }
    }
    @ViewBuilder private func rowMenu(_ ids: Set<String>) -> some View {
        Button("Approve") { repository.approve(ruleIDs: Array(ids)) }
        Button("Enable") { apply { try repository.setEnabled(true, ruleIDs: Array(ids)) } }
        Button("Disable") { apply { try repository.setEnabled(false, ruleIDs: Array(ids)) } }
        Button("Make Permanent") { apply { try repository.makePermanent(ruleIDs: Array(ids)) } }
        Divider()
        Button("Delete", role: .destructive) {
            selection = ids
            confirmDelete = true
        }
    }

    private func ruleList(_ list: [RuleRow]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(RuleSort.allCases) { s in
                        Button {
                            query.sort = s
                        } label: {
                            if query.sort == s {
                                Label(s.title(dateOrdered: dateOrdered), systemImage: "checkmark")
                            } else {
                                Text(verbatim: s.title(dateOrdered: dateOrdered))
                            }
                        }
                    }
                } label: {
                    Text(verbatim: tr("Process · %@", query.sort.title(dateOrdered: dateOrdered))).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().frame(width: 150, alignment: .leading).help("Sort rules")
                Image(systemName: "person").frame(width: 20).help("Process owner").accessibilityLabel("Process owner")
                Image(systemName: "circle.dotted").frame(width: 18).help("Status").accessibilityLabel("Status")
                Image(systemName: "checkmark").frame(width: 20).help("Enabled").accessibilityLabel("Enabled")
                Text("Rule")
                Spacer()
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt5)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt7))
            List(selection: $selection) {
                ForEach(RuleEntry.entries(list, sort: query.sort, item: item)) { e in
                    RuleLine(
                        row: e.row, showProcess: e.showProcess, locked: settingsStore.editingLocked, dateText: screen.dateText(e.row, item: item),
                        onToggle: toggleHandler(e.row.id))
                }
            }
            .listStyle(.plain)
            .contextMenu(forSelectionType: String.self) { ids in
                rowMenu(ids)
            } primaryAction: { _ in
                showInspector = true
            }
            .onDeleteCommand { if !selection.isEmpty && !settingsStore.editingLocked { confirmDelete = true } }
            .overlay { if list.isEmpty { empty } }
        }
    }

    private func blocklistTable(_ list: [RuleRow]) -> some View {
        Table(list, selection: $selection) {
            TableColumn("") { row in
                HStack(spacing: 4) {
                    Circle().fill(row.meta.approved ? .clear : .blue).frame(width: 7, height: 7).help("Unapproved")
                    Toggle("Enabled", isOn: Binding(get: { row.rule.enabled != false }, set: { toggleHandler(row.id)($0) })).labelsHidden().toggleStyle(
                        .checkbox
                    ).disabled(settingsStore.editingLocked)
                }
            }.width(44)
            TableColumn("Endpoint") { row in
                HStack(spacing: 6) {
                    Image(systemName: row.endpointSymbol).foregroundStyle(.secondary).frame(width: 16)
                    Text(verbatim: row.endpoint).lineLimit(1).truncationMode(.middle)
                }.opacity(row.active ? 1 : 0.5)
            }
            TableColumn("Last used") { row in
                Text(verbatim: row.meta.lastUsedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("never")).font(.callout).foregroundStyle(
                    .secondary)
            }.width(min: 100, ideal: 140)
            TableColumn("Use count") { row in
                Text(verbatim: row.meta.useCount > 0 ? "\(row.meta.useCount.formatted())×" : tr("never")).font(.callout.monospacedDigit()).foregroundStyle(
                    .secondary)
            }.width(min: 60, ideal: 80)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            rowMenu(ids)
        } primaryAction: { _ in
            showInspector = true
        }
        .onDeleteCommand { if !selection.isEmpty && !settingsStore.editingLocked { confirmDelete = true } }
        .overlay { if list.isEmpty { empty } }
    }

    @ViewBuilder private var empty: some View {
        if repository.rules.isEmpty && !isBlocklist {
            ContentUnavailableView {
                Label("No rules yet", systemImage: "list.bullet.rectangle")
            } description: {
                Text(
                    """
                    Rules decide which programs may connect to which servers. Create one, answer a connection alert, or load a small synthetic example \
                    set to explore the interface.
                    """
                )
            } actions: {
                Button("New Rule") { showingNew = true }.buttonStyle(.borderedProminent).disabled(settingsStore.editingLocked)
                Button("Load Example Rules") {
                    apply { try screen.loadExamples() }
                }.disabled(settingsStore.editingLocked)
            }
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if query.filter.isActive {
            ContentUnavailableView {
                Label("No rule matches the filters", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Filters in the toolbar hide rules. Reset them to see every rule in this list.")
            } actions: {
                Button("Reset Filters") { query.filter = RuleFilter() }
            }
        } else if isBlocklist, query.entryFilter != .all {
            ContentUnavailableView {
                Label("No entry matches", systemImage: item.symbol)
            } description: {
                Text("Choose All above to see every entry of this blocklist.")
            } actions: {
                Button("Show All Entries") { query.entryFilter = .all }
            }
        } else {
            ContentUnavailableView {
                Label {
                    Text(verbatim: item.emptyTitle)
                } icon: {
                    Image(systemName: item.symbol)
                }
            } description: {
                Text(verbatim: item.explanation + " " + item.emptyHint)
            } actions: {
                switch item {
                case .blocklist: Button("Import List File…") { importing = .blocklist }.disabled(settingsStore.editingLocked)
                case .maintenance, .suggestion, .recentChanges, .recentlyUsed: EmptyView()
                default: Button("New Rule") { showingNew = true }.disabled(settingsStore.editingLocked)
                }
            }
        }
    }
    // MARK: inspector
    @ViewBuilder private func inspector(_ list: [RuleRow]) -> some View {
        if case .suggestion(.expiredTemporary) = item, selection.count == 1, let id = selection.first,
            let rule = repository.expiredTemporary.first(where: { $0.id == id })
        {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("Expired").font(.title3.weight(.semibold))
                } icon: {
                    Image(systemName: "hourglass.bottomhalf.filled").foregroundStyle(.green)
                }
                Text(verbatim: RuleSummary.processName(rule.process) + ": " + RuleSummary.describe(rule)).textSelection(.enabled)
                if let d = rule.lifetime?.deadline {
                    Text("Ran out \(d.formatted(date: .abbreviated, time: .shortened)).").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
        } else if selection.count == 1, let id = selection.first, let rule = repository.rule(id) {
            RuleEditorView(now: repository.now, rule: rule, style: .inspector, onDone: { screen.ruleEdited() }).id(
                rule.id + "\(repository.metadata(for: rule.id).modifiedAt.timeIntervalSince1970)")
        } else if selection.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text("\(selection.count) rules selected").font(.title3.weight(.semibold))
                } icon: {
                    Image(systemName: "checklist")
                }
                Button {
                    apply { try repository.setEnabled(true, ruleIDs: Array(selection)) }
                } label: {
                    Label("Enable", systemImage: "checkmark.square")
                }
                Button {
                    apply { try repository.setEnabled(false, ruleIDs: Array(selection)) }
                } label: {
                    Label("Disable", systemImage: "square")
                }
                Button {
                    repository.approve(ruleIDs: Array(selection))
                } label: {
                    Label("Approve", systemImage: "checkmark.seal")
                }
                Button {
                    apply { try repository.makePermanent(ruleIDs: Array(selection)) }
                } label: {
                    Label("Make Permanent", systemImage: "infinity")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete…", systemImage: "trash")
                }.disabled(settingsStore.editingLocked)
                Spacer()
            }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            switch item {
            case .group(let id): GroupInspector(groupID: id, error: $error)
            case .blocklist(let id): BlocklistInspector(groupID: id, error: $error, importing: { importing = .blocklist })
            case .profile(let id?): ProfileInspector(profileID: id, error: $error)
            default:
                InfoPanel(
                    text: item.explanation + " "
                        + tr("Select a rule to edit it. A rule is active when it is enabled, its group and profile are active, and the network filter is on."))
            }
        }
    }
    private func apply(_ work: () throws -> Void) { do { try work() } catch { self.error = String(describing: error) } }
}

/// One rule in the list: process (first row of a cluster), owner, status, enabled box, verdict, sentence and badges.
private struct RuleLine: View {
    let row: RuleRow
    let showProcess: Bool
    let locked: Bool
    let dateText: String?
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            processCell.frame(width: 150, alignment: .leading)
            Image(systemName: RuleOwnerInfo.symbol(row.rule.userID)).foregroundStyle(.secondary).frame(width: 20)
                .help(RuleOwnerInfo.title(row.rule.userID)).accessibilityLabel(Text(verbatim: RuleOwnerInfo.title(row.rule.userID)))
            statusIcon.frame(width: 18)
            Toggle("Enabled", isOn: Binding(get: { row.rule.enabled != false }, set: { onToggle($0) })).labelsHidden().toggleStyle(.checkbox).disabled(locked)
                .help(row.active ? "Active" : "Inactive: disabled, in an inactive group or profile, or the filter is off").frame(width: 20)
            VerdictGlyph(action: row.rule.action)
            Image(systemName: directionSymbol).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.summary).lineLimit(1).truncationMode(.tail)
                if let n = row.rule.notes { Text(verbatim: n).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }.layoutPriority(1).help(row.status)
            Spacer(minLength: 4)
            if let t = RuleSummary.lifetimeText(row.rule.lifetime, now: row.now) { Text(verbatim: t).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if let dateText { Text(verbatim: dateText).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            if let p = row.profileName { PillBadge(text: p, tint: Theme.Kind.profile.tint).frame(maxWidth: 110) }
            if let g = row.groupName { PillBadge(text: g).frame(maxWidth: 140) }
        }
        .opacity(row.active ? 1 : 0.5)
        .padding(.vertical, Theme.Spacing.pt2).padding(.top, showProcess ? Theme.Spacing.pt4 : 0)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var processCell: some View {
        if showProcess {
            HStack(spacing: 6) {
                RuleProcessIcon(pattern: row.rule.process, size: 22)
                Text(verbatim: row.processName).font(.headline).lineLimit(1).truncationMode(.tail)
            }.help(row.rule.process?.path ?? row.processName)
        } else {
            Color.clear.frame(height: 1)
        }
    }
    private var directionSymbol: String {
        switch row.rule.direction {
        case .some(.incoming): "arrow.down.left"
        case .some(.outgoing): "arrow.up.right"
        case .none: "arrow.up.arrow.down"
        }
    }
    @ViewBuilder private var statusIcon: some View {
        if !row.meta.approved {
            Image(systemName: "circle.fill").font(.system(size: Theme.FontSize.pt8)).foregroundStyle(.blue).help("Unapproved").accessibilityLabel("Unapproved")
        } else if let kind = row.rule.lifetime?.kind, kind != .forever {
            Image(systemName: "hourglass").foregroundStyle(.green).help(RuleSummary.lifetimeText(row.rule.lifetime, now: row.now) ?? "Temporary")
                .accessibilityLabel("Temporary")
        } else if (row.rule.priority ?? 0) > 0 {
            Image(systemName: "arrow.up.circle").foregroundStyle(.orange).help("Raised priority").accessibilityLabel("Raised priority")
        } else if locked {
            Image(systemName: "lock").foregroundStyle(.secondary).help("Rule editing is turned off in Security settings.").accessibilityLabel("Locked")
        } else {
            Color.clear
        }
    }
}
