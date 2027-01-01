import SwiftUI

/// Middle and right panes of the rules window for one sidebar selection.
struct RulesContentView: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @Environment(Navigator.self) private var navigator
    let item: RuleSidebarItem
    /// Search text asked for from elsewhere ("Show Rules"). The list takes it and clears it.
    @Binding var searchRequest: String?
    /// Goes to another list.
    let showScope: (RuleSidebarItem) -> Void
    @State private var newRule: NewRule?
    @State private var error: String?
    /// More rules than can be brought back: only then is it asked first.
    @State private var confirmDelete: Set<String>?
    /// The blocklist a file is being imported into.
    @State private var importingInto: String?
    @State private var importingFile: ImportedFile?
    @State private var dropped = RuleFileDrop()
    @FocusState private var searching: Bool
    @State private var kept = KeptRows()

    /// The sheet for a new rule, with what was dropped to make it.
    private struct NewRule: Identifiable {
        let id = UUID()
        var prefill: [Carried] = []
    }

    private var locked: Bool { settingsStore.editingLocked }
    private var actions: RuleActions {
        RuleActions(
            screen: screen, repository: repository, history: history, item: item, report: { error = $0 }, ask: { confirmDelete = $0 }, showScope: showScope)
    }
    /// Whether the list is one the person named, which the page then says.
    private var named: Bool {
        switch item {
        case .group, .blocklist, .profile: true
        default: false
        }
    }

    var body: some View {
        let list = kept.rows(item, of: screen)
        let selection = screen.selection(item, rows: list)
        page(list, selection)
            .sheet(item: $newRule) { new in newRuleSheet(new) }
            .sheet(item: $importingFile, onDismiss: takeNextFile) { file in ruleFileSheet(file) }
            .confirmationDialog(
                "Delete \(confirmDelete?.count ?? 0) rules?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { if let ids = confirmDelete { actions.delete(ids, asked: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("So many rules cannot be brought back with Undo.")
            }
            .listImport(into: $importingInto) { _, outcome in
                if outcome.failed {
                    error = outcome.text
                } else {
                    history.say(outcome.text, offersUndo: history.undoName == tr("Import List File"))
                }
            }
            .errorAlert($error)
            .onAppear { takeSearchRequest() }
            .onChange(of: navigator.wantsNewRule, initial: true) { _, wanted in
                guard wanted else { return }
                navigator.wantsNewRule = false
                newRule = NewRule()
            }
            .task(id: repository.rules.count) { await screen.findPrograms() }
            .onChange(of: searchRequest) { takeSearchRequest() }
            .onChange(of: selection) { screen.selectionChanged(selection) }
    }

    /// The list, the column beside it, and what stands in the window's title bar for them.
    private func page(_ list: RuleRows, _ selection: Set<String>) -> some View {
        @Bindable var screen = screen
        // The inspector is a plain column: the system `.inspector` drew its own title-bar glass across the top of this view,
        // which blurred the sort row under the Rules scope bar.
        return HStack(spacing: 0) {
            // Each a section: without that, Tab went round the page over the list and never came to the rule beside it, nor to the sidebar.
            listColumn(list, selection).focusSection()
            if screen.showsInspector {
                Divider()
                RulesInspector(actions: actions, selection: selection, error: $error, importing: startImport)
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 340).background(.background.secondary).focusSection()
            }
        }
        .navigationTitle(named ? screen.title(item) : tr("Rules"))
        .navigationSubtitle(item.countText(list.count))
        .searchable(text: $screen.search, placement: .toolbar, prompt: Text("Search rules"))
        .searchFocused($searching)
        .background {
            Button("Search rules") { searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
        .toolbar { toolbar(selection) }
    }
    private func listColumn(_ list: RuleRows, _ selection: Set<String>) -> some View {
        // No control over a blocklist reads its rows, so none is made for them.
        let made = item.isBlocklist ? [] : list.made
        return VStack(spacing: 8) {
            if named { RulesScopeHeader(actions: actions, importing: startImport) }
            if item.hasControls(count: list.count) { RulesControlBar(actions: actions, list: made, selection: selection) }
            RulesNotices()
            if !item.isBlocklist && item != .suggestion(.expiredTemporary) && !(repository.groupsTakingRules().isEmpty && repository.profiles.isEmpty) {
                RuleShelf(actions: actions)
            }
            if case .blocklist(let id) = item {
                BlocklistTableView(actions: actions, groupID: id, list: list, selection: selection) { empty }
            } else {
                RuleListView(actions: actions, list: made, selection: selection, drop: drop) { empty }
            }
        }
        .padding([.horizontal, .top], Theme.Spacing.pt12)
        .motion(.standard, value: repository.shownRuleGroups.map(\.id) + repository.shownProfiles.map(\.id))
    }
    private var empty: some View { RulesEmptyView(actions: actions, newRule: { newRule = NewRule() }, importing: startImport) }

    @ToolbarContentBuilder private func toolbar(_ selection: Set<String>) -> some ToolbarContent {
        ToolbarItemGroup {
            if !item.isBlocklist {
                RuleFilterButton(filter: filter, verdicts: RuleFilter.verdictChoices(in: item))
                Button {
                    newRule = NewRule()
                } label: {
                    Label("New Rule", systemImage: "plus").labelStyle(.titleAndIcon)
                }.disabled(locked).help("Create a new rule")
            }
            if item == .unapproved || screen.hasUnapproved(selection) {
                Button {
                    actions.approve(selection)
                } label: {
                    Label("Approve", systemImage: "checkmark.seal")
                }.disabled(!screen.hasUnapproved(selection)).help("Approve selected rules")
            }
            Button(role: .destructive) {
                actions.delete(selection)
            } label: {
                Label("Delete", systemImage: "trash")
            }.disabled(selection.isEmpty || locked).help("Delete selected rules")
            InspectorToggle(isShown: Bindable(screen).showsInspector)
        }
    }
    private var filter: Binding<RuleFilter> {
        let screen = screen
        let item = item
        return Binding(
            get: { screen.query(item).filter },
            set: { value in
                var query = screen.query(item)
                query.filter = value
                screen.setQuery(query, for: item)
            })
    }
    private func takeSearchRequest() {
        if let r = searchRequest {
            screen.search = r
            filter.wrappedValue = RuleFilter()
            searchRequest = nil
        }
    }
    private func startImport() { if case .blocklist(let id) = item { importingInto = id } }

    /// The group on the page, when it takes rules of the person's own.
    private var groupForNewRules: String? { item.groupForNewRule.flatMap { repository.takesRules($0) ? $0 : nil } }
    private func newRuleSheet(_ new: NewRule) -> some View {
        RuleEditorView(
            now: repository.now, rule: nil, group: groupForNewRules, profile: item.profileForNewRule, prefill: new.prefill, style: .sheet,
            onDone: { id in
                newRule = nil
                if let id { actions.reveal(id) }
            }
        ).frame(width: 520, height: 640)
    }
    @ViewBuilder private func ruleFileSheet(_ file: ImportedFile) -> some View {
        if let rules = file.rules {
            RuleImportSheet(name: file.url.deletingPathExtension().lastPathComponent, rules: rules, group: groupForNewRules) {
                showScope(.group($0))
            }
        } else {
            PolicyFileSheet(file: file.url)
        }
    }
    private func takeNextFile() {
        if let url = dropped.next() {
            importingFile = ImportedFile(url: url, rules: RuleFile.rules(at: url))
        } else if let problem = dropped.problem() {
            error = problem
        }
    }
    private func drop(_ items: [Carried]) {
        let files = items.compactMap(\.file)
        if !files.isEmpty {
            dropped.add(files)
            if importingFile == nil { takeNextFile() }
        } else if items.contains(where: { $0.app != nil || !$0.sites.isEmpty }) {
            newRule = NewRule(prefill: items)
        }
    }
}
