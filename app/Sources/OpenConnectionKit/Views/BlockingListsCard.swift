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
    @State private var importingInto: String?

    init(page: BlockingPageState, open: @escaping (MainDestination) -> Void, addList: @escaping (String, String) -> Void) {
        self.page = page
        changes = BlockingChanges(page: page)
        self.open = open
        self.addList = addList
    }
    private var locked: Bool { settingsStore.editingLocked }

    private var listGroups: [RuleGroup] {
        // The person's own list of sites has a card of its own.
        let own = repository.ownBlocklist?.id
        return repository.shownBlocklists.filter { $0.id != own }
    }
    var body: some View {
        PageCard("Lists") {
            Button("Add List…") { addList("", "") }.disabled(locked)
        } content: {
            rows
        }
        .takes(
            "Add as a List", accepting: [.file], isOff: locked,
            address: AddressDrop(matches: { _ in true }, take: { addList("", $0.absoluteString) })
        ) { importFiles($0.compactMap(\.file)) }
        .motion(.standard, value: [imported?.outcome.text ?? "", importingFile ?? ""])
        // Beside the card, not around it: under another file picker only one of the two would open.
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
        Button("Manage Online Lists…") { open(.subscriptions()) }.buttonStyle(.link)
    }
    private func importFiles(_ urls: [URL]) {
        Task {
            var failures: [String] = []
            for url in urls {
                imported = nil
                importingFile = url.lastPathComponent
                await Task.yield()  // the progress line shows before a long file is read
                importFile(url, failures: &failures)
                importingFile = nil
            }
            // A file that worked after one that did not must not be all the person hears.
            if !failures.isEmpty { imported = (nil, CommandOutcome(text: failures.joined(separator: "\n"), failed: true)) }
        }
    }
    private func importFile(_ url: URL, failures: inout [String]) {
        do {
            let result = try repository.importListFile(url, history: history)
            imported = (result.groupID, CommandOutcome(text: result.notice, failed: false))
            page.show(["list:" + result.groupID])
        } catch { failures.append(tr("Could not import %@: %@", url.lastPathComponent, errorText(error))) }
    }
}
