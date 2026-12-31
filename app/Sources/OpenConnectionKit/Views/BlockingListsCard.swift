import SwiftUI
import PolicyCore

/// The lists other people keep, on the Blocking page: switched on and off, added from the web or a file.
struct BlockingListsCard: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    private let page: BlockingPageState
    var open: (MainDestination) -> Void
    var addList: (_ name: String, _ url: String) -> Void
    private let changes: BlockingChanges
    @State private var commands = SubscriptionCommands()
    /// What the last import said, under the list it made or changed (nil: under the card's lists).
    @State private var imported: (list: String?, outcome: CommandOutcome)?
    @State private var importingFile: String?
    @State private var choosingFile = false
    @State private var importingInto: String?

    init(page: BlockingPageState, open: @escaping (MainDestination) -> Void, addList: @escaping (String, String) -> Void) {
        self.page = page
        changes = BlockingChanges(page: page)
        self.open = open
        self.addList = addList
    }
    private var locked: Bool { settingsStore.editingLocked }

    private var listGroups: [RuleGroup] {
        repository.shownBlocklists.filter { repository.groupMetadata[$0.id]?.name != RuleRepository.myBlocklistName }
    }
    var body: some View {
        PageCard("Lists") {
            // The picker hangs on the menu: two on one view, and only one of them opens.
            addMenu.fileImporter(isPresented: $choosingFile, allowedContentTypes: [.plainText, .text, .data], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { importFiles(urls) }
            }
        } content: {
            rows
        }
        .takes("Import as a List", accepting: [.file], isOff: locked) { importFiles($0.compactMap(\.file)) }
        .motion(.standard, value: [imported?.outcome.text ?? "", importingFile ?? ""])
        // Beside the card, not around it: under the picker of the Add List menu only one of the two would open.
        .background {
            Color.clear.listImport(into: $importingInto) { id, outcome in
                imported = (id, outcome)
                if !outcome.failed { page.show(["list:" + id]) }
            }
        }
        // "2 sites added" is no longer true once that was undone. Something to redo appears with an undo only.
        .onChange(of: history.redoName) { _, redo in if redo != nil { imported = nil } }
        // A list made in the sheet shows up here, so the page says which one it is.
        .onChange(of: listGroups.map(\.id)) { old, new in
            let added = new.filter { !old.contains($0) }
            if !added.isEmpty { page.show(added.map { "list:" + $0 }) }
        }
    }
    @ViewBuilder private var rows: some View {
        if listGroups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                EmptyRow("Lists name the sites that track you. Start with the ones that come with OpenConnection.")
                Button("Add the Built-in Lists") { changes.act(tr("Add the Built-in Lists")) { try repository.installMissingBuiltInBlocklists() } }
                    .disabled(locked)
            }
        }
        ForEach(listGroups, id: \.id) { g in
            BlockingListRow(changes: changes, group: g, open: open, commands: commands, imported: imported, importingInto: $importingInto)
                .highlighted(page.lit.contains("list:" + g.id)).id("list:" + g.id).transition(.card)
        }
        if let name = importingFile {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: tr("Importing %@…", name)).font(.callout).foregroundStyle(.secondary)
            }
        }
        if let imported, imported.list == nil { OutcomeLine(outcome: imported.outcome) }
    }
    private func importFiles(_ urls: [URL]) {
        Task {
            for url in urls {
                imported = nil
                importingFile = url.lastPathComponent
                await Task.yield()  // the progress line shows before a long file is read
                importFile(url)
                importingFile = nil
            }
        }
    }
    private func importFile(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try history.perform(tr("Import List")) { try repository.importList(Data(contentsOf: url), fileName: url.lastPathComponent) }
            imported = (result.groupID, CommandOutcome(text: ImportNotice.text(imported: result.imported, rejected: result.rejected), failed: false))
            page.show(["list:" + result.groupID])
        } catch { imported = (nil, CommandOutcome(text: tr("Could not import %@: %@", url.lastPathComponent, errorText(error)), failed: true)) }
    }
    private var addMenu: some View {
        Menu("Add List") {
            let missing = BuiltInBlocklists.catalogue.filter { repository.builtInGroup($0.id) == nil }
            if !missing.isEmpty {
                Section("Comes with OpenConnection") {
                    ForEach(missing) { item in Button(tr(item.name)) { changes.act(tr("Add List")) { _ = try repository.installBuiltIn(item) } } }
                }
            }
            Section("From the Web, Kept Up to Date") {
                ForEach(SuggestedSubscription.Purpose.allCases, id: \.self) { purpose in
                    Menu(purpose.title) {
                        ForEach(BuiltInBlocklists.suggestions(for: purpose)) { list in
                            Button {
                                addList(list.name, list.url)
                            } label: {
                                Text(verbatim: list.name)
                                Text(verbatim: tr(list.summary))
                            }
                            .disabled(repository.has(list))
                        }
                    }
                }
                Button("Another Web Address…") { addList("", "") }
            }
            Divider()
            Button("From a File…") { choosingFile = true }
            Button("Manage Online Lists…") { open(.subscriptions()) }
        }
        .fixedSize().disabled(locked)
    }
}
