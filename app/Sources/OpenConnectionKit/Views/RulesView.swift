import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

struct RuleRow: Identifiable {
    let rule: Rule
    let meta: RuleMetadata
    let active: Bool
    let groupName: String?
    let profileName: String?
    /// The time the row was built for: expiry texts are relative to it.
    let now: Date
    var id: String { rule.id }
    var processName: String { RuleSummary.processName(rule.process) }
    var summary: String { RuleSummary.describe(rule) }
    var status: String {
        var parts: [String] = []
        if !meta.approved { parts.append("Unapproved") }
        if let l = RuleSummary.lifetimeText(rule.lifetime, now: now) { parts.append(l) }
        if (rule.priority ?? 0) > 0 { parts.append("Priority") }
        if meta.useCount > 0 { parts.append("Used \(meta.useCount)×") }
        return parts.joined(separator: " · ")
    }
    /// The server text of a rule ("doubleclick.net"), used by blocklist entries.
    var endpoint: String {
        let d = rule.destination
        let values = d?.values ?? d?.value.map { [$0] } ?? []
        return values.isEmpty ? RuleSummary.destinationText(d) : values.joined(separator: ", ")
    }
    var endpointSymbol: String {
        switch rule.destination?.kind {
        case .domain?: "globe"
        case .host?: "server.rack"
        case .ip?, .cidr?: "network"
        default: "asterisk"
        }
    }
}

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
        case .group: .teal
        case .blocklist: .red
        case .profile: .indigo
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

// MARK: filters and sorting (local to the rules window)

private enum RuleOwnerKind: CaseIterable, Hashable {
    case me, anyone, system
    var title: String {
        switch self {
        case .me: tr("Me")
        case .anyone: tr("Anyone")
        case .system: tr("System")
        }
    }
    var symbol: String {
        switch self {
        case .me: "person"
        case .anyone: "person.2"
        case .system: "gearshape"
        }
    }
    static func of(_ rule: Rule) -> RuleOwnerKind {
        guard let id = rule.userID else { return .anyone }
        return id == 0 ? .system : (id == getuid() ? .me : .anyone)
    }
}
private enum RuleProcessKind: CaseIterable, Hashable {
    case application, background, macOS
    var title: String {
        switch self {
        case .application: tr("Application")
        case .background: tr("Background Process")
        case .macOS: tr("macOS Process")
        }
    }
    var symbol: String {
        switch self {
        case .application: "macwindow"
        case .background: "terminal"
        case .macOS: "apple.terminal"
        }
    }
    static func of(_ rule: Rule) -> RuleProcessKind? {
        guard let path = rule.process?.path else { return nil }
        if ["/System/", "/usr/", "/sbin/", "/bin/"].contains(where: path.hasPrefix) { return .macOS }
        return path.contains(".app") ? .application : .background
    }
}

/// Toolbar toggles and the "more filters" popover. Empty sets mean "no restriction".
private struct RuleFilter: Equatable {
    var verdicts = Set<Action>()
    var directions = Set<Direction>()
    var owners = Set<RuleOwnerKind>()
    var processKinds = Set<RuleProcessKind>()
    var servers = Set<DestinationKind>()
    var isActive: Bool { !(verdicts.isEmpty && directions.isEmpty && owners.isEmpty && processKinds.isEmpty && servers.isEmpty) }
    func matches(_ r: Rule) -> Bool {
        if !verdicts.isEmpty && !verdicts.contains(r.action) { return false }
        if !directions.isEmpty, let d = r.direction, !directions.contains(d) { return false }
        if !owners.isEmpty && !owners.contains(RuleOwnerKind.of(r)) { return false }
        if !processKinds.isEmpty { guard let k = RuleProcessKind.of(r), processKinds.contains(k) else { return false } }
        if !servers.isEmpty {
            let kind = r.destination?.kind ?? .any
            if !servers.contains(kind) && !(kind == .cidr && servers.contains(.ip)) { return false }
        }
        return true
    }
}

private enum RuleSort: String, CaseIterable, Identifiable {
    case natural, modified, lastUsed, usage, action
    var id: String { rawValue }
    func title(dateOrdered: Bool) -> String {
        switch self {
        case .natural: dateOrdered ? tr("Date") : tr("Process Name")
        case .modified: tr("Modification Date")
        case .lastUsed: tr("Last Used Date")
        case .usage: tr("Usage")
        case .action: tr("Action")
        }
    }
}

private enum EntryFilter: String, CaseIterable, Identifiable {
    case all, used, disabled, unapproved
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: tr("All")
        case .used: tr("Used")
        case .disabled: tr("Disabled")
        case .unapproved: tr("Unapproved")
        }
    }
}

private struct RuleEntry: Identifiable {
    let row: RuleRow
    let showProcess: Bool
    var id: String { row.id }
}

private func membership<T: Hashable & Sendable>(_ set: Binding<Set<T>>, _ value: T) -> Binding<Bool> {
    let box = set
    return Binding(get: { box.wrappedValue.contains(value) }, set: { on in if on { box.wrappedValue.insert(value) } else { box.wrappedValue.remove(value) } })
}

/// Middle and right panes of the rules window for one sidebar selection.
struct RulesContentView: View {
    @Bindable var model: AppModel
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
    @State private var filter = RuleFilter()
    @State private var showFilters = false
    @State private var sort: RuleSort
    @State private var entryFilter: EntryFilter = .all

    enum ImportKind: Identifiable {
        case blocklist, rules
        var id: Int { hashValue }
    }

    init(model: AppModel, item: RuleSidebarItem, embedded: Bool = false) {
        self.embedded = embedded
        self.model = model
        self.item = item
        if case .blocklist = item { _sort = State(initialValue: .lastUsed) } else { _sort = State(initialValue: .natural) }
    }

    private var store: RuleStore { model.store }
    private var isBlocklist: Bool { if case .blocklist = item { true } else { false } }
    /// Lists that the query already orders by date. They are never clustered by process.
    private var dateOrdered: Bool { item == .recentlyUsed || item == .recentChanges }
    private var rows: [RuleRow] {
        var rules = RuleQuery.rules(in: store, item: item, search: search, changeKind: changeKind, unusedPeriod: unusedPeriod)
        if !isBlocklist && filter.isActive { rules = rules.filter { filter.matches($0) } }
        var out = rules.map { r in
            RuleRow(
                rule: r, meta: store.metadata(for: r.id), active: store.isActive(r), groupName: r.groupID.map(store.groupName),
                profileName: r.profileID.flatMap { id in store.profiles.first { $0.id == id }?.name }, now: store.now)
        }
        if isBlocklist {
            switch entryFilter {
            case .all: break
            case .used: out = out.filter { $0.meta.useCount > 0 }
            case .disabled: out = out.filter { $0.rule.enabled == false }
            case .unapproved: out = out.filter { !$0.meta.approved }
            }
        }
        switch sort {
        case .natural: break
        case .modified: out.sort { $0.meta.modifiedAt > $1.meta.modifiedAt }
        case .lastUsed: out.sort { ($0.meta.lastUsedAt ?? .distantPast) > ($1.meta.lastUsedAt ?? .distantPast) }
        case .usage: out.sort { $0.meta.useCount > $1.meta.useCount }
        case .action: out.sort { $0.rule.action.rawValue < $1.rule.action.rawValue }
        }
        return out
    }
    /// Rows with a flag that marks the first row of each process cluster (only the first row shows the process).
    private func entries(_ list: [RuleRow]) -> [RuleEntry] {
        let cluster = sort == .natural && !dateOrdered
        var previous: String?
        return list.map { row in
            defer { previous = row.processName }
            return RuleEntry(row: row, showProcess: !cluster || previous != row.processName)
        }
    }
    private var title: String {
        switch item {
        case .group(let id), .blocklist(let id): store.groupName(id)
        case .profile(let id): id.flatMap { id in store.profiles.first { $0.id == id }?.name } ?? tr("Effective in all profiles")
        default: item.title
        }
    }
    private var headerTitle: String {
        switch item {
        case .all: tr("All Rules")
        case .active: tr("Active Rules")
        case .denied: tr("Denied Rules")
        case .recentlyUsed: tr("Recently Used Rules")
        case .recentChanges: tr("Recent Changes")
        case .unapproved: tr("Unapproved Rules")
        case .temporary: tr("Temporary Rules")
        default: title
        }
    }
    private func subtitle(_ count: Int) -> String {
        if isBlocklist { return count == 1 ? tr("1 entry") : "\(count.formatted()) " + tr("entries") }
        return count == 0 ? tr("No rules") : count == 1 ? tr("1 rule") : "\(count.formatted()) " + tr("rules")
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
                        .overlay(alignment: .trailing) { headerAction.padding(.trailing, 14) }
                    explanationLine
                }
                controlBar(list: list)
                notices
                if isBlocklist { blocklistTable(list) } else { ruleList(list) }
            }
            .padding([.horizontal, .top], 12)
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
                store: store, rule: nil, group: { if case .group(let g) = item { g } else { nil } }(),
                profile: { if case .profile(let p) = item { p } else { nil } }(), style: .sheet,
                onDone: {
                    showingNew = false
                    model.simulation.refresh()
                }
            ).frame(width: 520, height: 640)
        }
        .confirmationDialog("Delete \(selection.count) rule\(selection.count == 1 ? "" : "s")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                apply {
                    try store.delete(ruleIDs: Array(selection))
                    selection = []
                    model.simulation.refresh()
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
                apply {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let r = try store.importBlocklist(Data(contentsOf: url), name: store.groupName(id), into: id)
                    model.notice = "Imported \(r.imported) entries" + (r.rejectedLines.isEmpty ? "." : "; skipped \(r.rejectedLines.count) invalid lines.")
                }
            }
        }
        .errorAlert($error)
        .onChange(of: item) { selection = [] }
        // The inspector opens with the first selection, so an empty "Information" column does not take a third of the window.
        .onChange(of: selection) { _, new in if !new.isEmpty, !showInspector { showInspector = true } }
        .onAppear {
            if let r = model.ruleSearchRequest {
                search = r
                model.ruleSearchRequest = nil
            }
        }
        .onChange(of: model.ruleSearchRequest) {
            if let r = model.ruleSearchRequest {
                search = r
                model.ruleSearchRequest = nil
            }
        }
        .onChange(of: selection) {
            if store.settings.advanced.approveRulesAutomatically { store.approve(ruleIDs: selection.filter { !store.metadata(for: $0).approved }) }
        }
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
                        filter.isActive ? tr("Filtered") : tr("Filter"),
                        systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
                    ).labelStyle(.titleAndIcon)
                }
                .help("Show only some rules: allow or deny, incoming, owner, program type, server").popover(isPresented: $showFilters, arrowEdge: .bottom) {
                    filterPopover
                }
                Button {
                    showingNew = true
                } label: {
                    Label("New Rule", systemImage: "plus").labelStyle(.titleAndIcon)
                }.disabled(store.editingLocked).help("Create a new rule")
            }
            if item == .unapproved || selection.contains(where: { !store.metadata(for: $0).approved }) {
                Button {
                    store.approve(ruleIDs: Array(selection))
                } label: {
                    Label("Approve", systemImage: "checkmark.seal")
                }.disabled(selection.isEmpty).help("Approve selected rules")
            }
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }.disabled(selection.isEmpty || store.editingLocked).help("Delete selected rules")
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
            Toggle(isOn: membership($filter.verdicts, .allow)) { Label("Allowing rules", systemImage: "checkmark.circle") }
            Toggle(isOn: membership($filter.verdicts, .deny)) { Label("Denying rules", systemImage: "xmark.circle") }
            Toggle(isOn: membership($filter.directions, .incoming)) { Label("Incoming connections", systemImage: "arrow.down.left.circle") }
            Divider().padding(.vertical, 2)
            Text("Process Owner").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(RuleOwnerKind.allCases, id: \.self) { k in Toggle(isOn: membership($filter.owners, k)) { Label(k.title, systemImage: k.symbol) } }
            Divider().padding(.vertical, 2)
            Text("Process Type").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(RuleProcessKind.allCases, id: \.self) { k in Toggle(isOn: membership($filter.processKinds, k)) { Label(k.title, systemImage: k.symbol) } }
            Divider().padding(.vertical, 2)
            Text("Server").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach([DestinationKind.any, .domain, .host, .ip], id: \.self) { k in Toggle(k.title, isOn: membership($filter.servers, k)) }
            Divider().padding(.vertical, 2)
            Button("Reset Filters") { filter = RuleFilter() }.disabled(!filter.isActive)
        }
        .toggleStyle(.checkbox).padding(14).frame(minWidth: 230)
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
            }.disabled(store.editingLocked).help("Add entries from a text file with one server per line")
        case .maintenance, .suggestion: EmptyView()
        default:
            Button {
                showingNew = true
            } label: {
                Label("New Rule", systemImage: "plus")
            }.buttonStyle(.borderedProminent).disabled(store.editingLocked).help("Create a new rule")
        }
    }
    /// What the selected list shows, in one line under the title.
    private var explanationLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(verbatim: item.explanation).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
        }.font(.callout).padding(.horizontal, 4)
    }

    private func hasControls(_ count: Int) -> Bool {
        switch item {
        case .recentChanges, .blocklist: true
        case .unapproved, .temporary: count > 0
        case .maintenance(let k): k == .unused || (count > 0 && k != .noIdentityCheck)
        case .suggestion: count > 0
        default: false
        }
    }
    @ViewBuilder private func controlBar(list: [RuleRow]) -> some View {
        let count = list.count
        if hasControls(count) {
            HStack(spacing: 8) {
                if item == .recentChanges {
                    Picker("Show", selection: $changeKind) {
                        Text("All").tag(RecentChangeKind.all)
                        Text("Added").tag(RecentChangeKind.added)
                        Text("Modified").tag(RecentChangeKind.modified)
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                }
                if isBlocklist {
                    Picker("Entries", selection: $entryFilter) { ForEach(EntryFilter.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                        .labelsHidden().frame(maxWidth: 360)
                }
                if item == .unapproved && count > 0 {
                    Button("Approve and Select Next") { approveAndNext() }.disabled(selection.isEmpty)
                    Button("Approve All") { store.approve(ruleIDs: list.map(\.id)) }
                }
                if case .maintenance(let kind) = item { maintenanceBar(kind, list: list) }
                if case .suggestion(let kind) = item { suggestionBar(kind, list: list) }
                if item == .temporary && count > 0 {
                    Button("Make Permanent") { apply { try store.makePermanent(ruleIDs: selection.isEmpty ? list.map(\.id) : Array(selection)) } }
                }
                Spacer(minLength: 0)
            }.controlSize(.small)
        }
    }
    @ViewBuilder private var notices: some View {
        if store.editingLocked { Banner(text: "Rule editing is turned off in Security settings.") }
        if !model.filterEnabled { Banner(text: "The filter is off, so no rule applies.", tint: .red) }
        if let message = store.syncMessage { Banner(text: message) }
    }

    private func approveAndNext() {
        guard let current = selection.first else { return }
        store.approve(ruleIDs: [current])
        // Moves through the rows the user sees: the toolbar filter and the sort apply (BUG-CFG-04).
        let next = RuleReviewQueue.next(after: current, in: rows.map(\.id)) { !store.metadata(for: $0).approved }
        selection = next.map { [$0] } ?? []
    }
    @ViewBuilder private func maintenanceBar(_ kind: MaintenanceKind, list: [RuleRow]) -> some View {
        if kind == .unused { Picker("Unused for", selection: $unusedPeriod) { ForEach(UnusedPeriod.allCases) { Text($0.title).tag($0) } }.frame(width: 190) }
        if !list.isEmpty && kind != .noIdentityCheck {
            Button(
                kind == .redundant ? "Delete All Redundant Rules" : kind == .unused ? "Delete All Unused Rules" : "Delete All Invalid Rules", role: .destructive
            ) {
                apply {
                    try store.delete(ruleIDs: list.map(\.id))
                    model.simulation.refresh()
                }
            }.disabled(store.editingLocked)
        }
    }
    @ViewBuilder private func suggestionBar(_ kind: SuggestionKind, list: [RuleRow]) -> some View {
        let ids = selection.isEmpty ? list.map(\.id) : Array(selection)
        if kind == .expiredTemporary {
            Button("Make Permanent") {
                apply {
                    for id in ids { try store.makeExpiredPermanent(id) }
                    model.simulation.refresh()
                }
            }.disabled(store.editingLocked)
            Button("Dismiss") { for id in ids { store.dismissExpired(id) } }
        } else {
            Button("Make Permanent") {
                apply {
                    try store.makePermanent(ruleIDs: ids)
                    model.simulation.refresh()
                }
            }.disabled(store.editingLocked)
            Button("Delete", role: .destructive) {
                apply {
                    try store.delete(ruleIDs: ids)
                    model.simulation.refresh()
                }
            }.disabled(store.editingLocked)
        }
    }

    // MARK: the list
    private func toggleHandler(_ id: String) -> (Bool) -> Void {
        { on in
            apply {
                try store.setEnabled(on, ruleIDs: [id])
                model.simulation.refresh()
            }
        }
    }
    private func dateText(_ row: RuleRow) -> String? {
        let date: Date? = item == .recentlyUsed ? row.meta.lastUsedAt : item == .recentChanges ? row.meta.modifiedAt : nil
        return date.map { $0.formatted(.relative(presentation: .named)) }
    }
    @ViewBuilder private func rowMenu(_ ids: Set<String>) -> some View {
        Button("Approve") { store.approve(ruleIDs: Array(ids)) }
        Button("Enable") { apply { try store.setEnabled(true, ruleIDs: Array(ids)) } }
        Button("Disable") { apply { try store.setEnabled(false, ruleIDs: Array(ids)) } }
        Button("Make Permanent") { apply { try store.makePermanent(ruleIDs: Array(ids)) } }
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
                            sort = s
                        } label: {
                            if sort == s {
                                Label(s.title(dateOrdered: dateOrdered), systemImage: "checkmark")
                            } else {
                                Text(verbatim: s.title(dateOrdered: dateOrdered))
                            }
                        }
                    }
                } label: {
                    Text(verbatim: tr("Process") + " · " + sort.title(dateOrdered: dateOrdered)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().frame(width: 150, alignment: .leading).help("Sort rules")
                Image(systemName: "person").frame(width: 20).help("Process owner").accessibilityLabel("Process owner")
                Image(systemName: "circle.dotted").frame(width: 18).help("Status").accessibilityLabel("Status")
                Image(systemName: "checkmark").frame(width: 20).help("Enabled").accessibilityLabel("Enabled")
                Text("Rule")
                Spacer()
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 7))
            List(selection: $selection) {
                ForEach(entries(list)) { e in
                    RuleLine(row: e.row, showProcess: e.showProcess, locked: store.editingLocked, dateText: dateText(e.row), onToggle: toggleHandler(e.row.id))
                }
            }
            .listStyle(.plain)
            .contextMenu(forSelectionType: String.self) { ids in
                rowMenu(ids)
            } primaryAction: { _ in
                showInspector = true
            }
            .onDeleteCommand { if !selection.isEmpty && !store.editingLocked { confirmDelete = true } }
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
                    ).disabled(store.editingLocked)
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
        .onDeleteCommand { if !selection.isEmpty && !store.editingLocked { confirmDelete = true } }
        .overlay { if list.isEmpty { empty } }
    }

    @ViewBuilder private var empty: some View {
        if store.rules.isEmpty && !isBlocklist {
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
                Button("New Rule") { showingNew = true }.buttonStyle(.borderedProminent).disabled(store.editingLocked)
                Button("Load Example Rules") {
                    apply {
                        try SampleData.load(into: store)
                        model.simulation.refresh()
                    }
                }.disabled(store.editingLocked)
            }
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if filter.isActive {
            ContentUnavailableView {
                Label("No rule matches the filters", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Filters in the toolbar hide rules. Reset them to see every rule in this list.")
            } actions: {
                Button("Reset Filters") { filter = RuleFilter() }
            }
        } else if isBlocklist, entryFilter != .all {
            ContentUnavailableView {
                Label("No entry matches", systemImage: item.symbol)
            } description: {
                Text("Choose All above to see every entry of this blocklist.")
            } actions: {
                Button("Show All Entries") { entryFilter = .all }
            }
        } else {
            ContentUnavailableView {
                Label {
                    Text(verbatim: emptyTitle)
                } icon: {
                    Image(systemName: item.symbol)
                }
            } description: {
                Text(verbatim: item.explanation + " " + emptyHint)
            } actions: {
                switch item {
                case .blocklist: Button("Import List File…") { importing = .blocklist }.disabled(store.editingLocked)
                case .maintenance, .suggestion, .recentChanges, .recentlyUsed: EmptyView()
                default: Button("New Rule") { showingNew = true }.disabled(store.editingLocked)
                }
            }
        }
    }
    private var emptyTitle: String {
        switch item {
        case .unapproved: tr("Nothing waits for review")
        case .temporary: tr("No temporary rules")
        case .denied: tr("No rule denies anything")
        case .maintenance, .suggestion: tr("Nothing to clean up")
        case .recentChanges: tr("No changes this week")
        case .recentlyUsed: tr("No rule was used this week")
        case .blocklist: tr("This blocklist is empty")
        case .group: tr("This group has no rules")
        case .profile: tr("This profile has no rules")
        default: tr("No rules in this list")
        }
    }
    private var emptyHint: String {
        switch item {
        case .unapproved: tr("Rules you create from alerts are listed here until you approve them.")
        case .temporary: tr("Choose a time limit in a rule or an alert to create one.")
        case .group, .profile: tr("Create a rule while this is selected to add it here.")
        case .blocklist: tr("Import a file with one server per line.")
        default: ""
        }
    }

    // MARK: inspector
    @ViewBuilder private func inspector(_ list: [RuleRow]) -> some View {
        if case .suggestion(.expiredTemporary) = item, selection.count == 1, let id = selection.first,
            let rule = store.expiredTemporary.first(where: { $0.id == id })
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
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        } else if selection.count == 1, let id = selection.first, let rule = store.rule(id) {
            RuleEditorView(store: store, rule: rule, style: .inspector, onDone: { model.simulation.refresh() }).id(
                rule.id + "\(store.metadata(for: rule.id).modifiedAt.timeIntervalSince1970)")
        } else if selection.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text("\(selection.count) rules selected").font(.title3.weight(.semibold))
                } icon: {
                    Image(systemName: "checklist")
                }
                Button {
                    apply { try store.setEnabled(true, ruleIDs: Array(selection)) }
                } label: {
                    Label("Enable", systemImage: "checkmark.square")
                }
                Button {
                    apply { try store.setEnabled(false, ruleIDs: Array(selection)) }
                } label: {
                    Label("Disable", systemImage: "square")
                }
                Button {
                    store.approve(ruleIDs: Array(selection))
                } label: {
                    Label("Approve", systemImage: "checkmark.seal")
                }
                Button {
                    apply { try store.makePermanent(ruleIDs: Array(selection)) }
                } label: {
                    Label("Make Permanent", systemImage: "infinity")
                }
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete…", systemImage: "trash")
                }.disabled(store.editingLocked)
                Spacer()
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            switch item {
            case .group(let id): GroupInspector(model: model, groupID: id, error: $error)
            case .blocklist(let id): BlocklistInspector(model: model, groupID: id, error: $error, importing: { importing = .blocklist })
            case .profile(let id?): ProfileInspector(model: model, profileID: id, error: $error)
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
            if let p = row.profileName { PillBadge(text: p, tint: .indigo).frame(maxWidth: 110) }
            if let g = row.groupName { PillBadge(text: g).frame(maxWidth: 140) }
        }
        .opacity(row.active ? 1 : 0.5)
        .padding(.vertical, 2).padding(.top, showProcess ? 4 : 0)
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
            Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.blue).help("Unapproved").accessibilityLabel("Unapproved")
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

/// Picks the rule that "Approve and Select Next" moves to.
enum RuleReviewQueue {
    /// The first unapproved id of the visible list, `current` excluded. nil when none is left.
    static func next(after current: String, in visible: [String], isUnapproved: (String) -> Bool) -> String? {
        visible.first { $0 != current && isUnapproved($0) }
    }
}
