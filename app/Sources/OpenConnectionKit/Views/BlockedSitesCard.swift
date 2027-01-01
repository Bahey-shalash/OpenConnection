import SwiftUI
import PolicyCore

/// "Sites You Blocked": the field that takes new ones, and the sites blocked for every app.
struct BlockedSitesCard: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    private let page: BlockingPageState
    let focusedRow: FocusState<String?>.Binding
    var addList: (_ name: String, _ url: String) -> Void
    /// A dropped address that may be a list, or a site to block.
    @State private var dropped: URL?
    private let changes: BlockingChanges
    @State private var newSite = ""
    @FocusState private var fieldFocused: Bool

    init(page: BlockingPageState, focusedRow: FocusState<String?>.Binding, addList: @escaping (String, String) -> Void) {
        self.addList = addList
        self.page = page
        changes = BlockingChanges(page: page)
        self.focusedRow = focusedRow
    }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        let rules = repository.myBlockedRules
        let problemText = SiteEntry.problem(in: newSite, covering: repository.blockedSite)
        return PageCard("Sites You Blocked") {
            field(problemText)
            EmptyRow("Blocks the site and everything under it, for every app. Connections that are already open end too.")
            ForEach(rules, id: \.id) { siteLine($0) }
        }
        .takes(
            "Block for Every App", accepting: [.site], own: .blocked, isOff: locked,
            address: AddressDrop(matches: ListAddress.isList, take: { dropped = $0 })
        ) { items in
            let names = items.flatMap(\.sites).compactMap(SiteEntry.host).map(SiteEntry.toBlock)
            changes.block(names)
        }
        .confirmationDialog(
            Text("Is this a list, or a site to block?"), isPresented: Binding(get: { dropped != nil }, set: { if !$0 { dropped = nil } }),
            titleVisibility: .visible, presenting: dropped
        ) { url in
            Button("Add as a List") { addList("", url.absoluteString) }
            if let host = SiteEntry.host(in: url.absoluteString) {
                Button(tr("Block %@", host)) { changes.block([SiteEntry.toBlock(host)]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            Text(verbatim: url.absoluteString)
        }
    }
    private func field(_ problemText: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("Site to block", text: $newSite, prompt: Text(verbatim: "ads.example.com")).accessibilityLabel("Site to block").textFieldStyle(
                    .roundedBorder
                )
                .focused($fieldFocused).onSubmit(blockTyped).onExitCommand { newSite = "" }
                Button("Block", action: blockTyped).disabled(toBlock.isEmpty || locked)
            }
            if let problemText {
                Text(verbatim: problemText).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .transition(.card).spoken(problemText)
            }
        }
        .motion(.quick, value: problemText)
    }
    private func siteLine(_ rule: Rule) -> some View {
        let name = rule.destination?.value ?? ""
        let row = "blocked:" + name
        let pause = SiteRows.whyNotBlocked(rule, in: repository)
        return HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                if let pause { Text(verbatim: pause).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if pause != nil, repository.blockedSite(covering: name.lowercased()) == nil {
                Button("Block") { changes.block([name]) }.controlSize(.small).disabled(locked).named(tr("Block"), for: name)
            }
            Button("Unblock") { unblock(rule) }.controlSize(.small).disabled(locked).named(tr("Unblock"), for: name)
        }
        .siteRow(row, mark: .blocked, focus: focusedRow, lit: page.lit.contains(row), name: name, delete: locked ? nil : { unblock(rule) }) { down in
            focusedRow.wrappedValue = SiteRows.step(from: focusedRow.wrappedValue, down: down, in: repository)
        }
        .contextMenu {
            Button("Copy") { Pasteboard.copy(name) }
            Button("Allow Anyway") { changes.allowInstead([name]) }.disabled(locked || IPAddressSyntax.isValid(name))
            Button("Unblock") { unblock(rule) }.disabled(locked)
        }
        .id(row)
    }
    /// The sites named in the field that are not blocked yet: people paste whole web addresses, and several at once.
    private var toBlock: [String] { SiteEntry.severalToBlock(in: newSite).hosts.filter { repository.blockedSite(covering: $0) == nil } }
    private func blockTyped() {
        fieldFocused = true
        let (hosts, others) = SiteEntry.severalToBlock(in: newSite)
        if toBlock.isEmpty {
            // Shows where the site already is.
            page.show(hosts.compactMap(repository.blockedSite).map { "blocked:" + $0 })
        } else if changes.block(toBlock) {
            newSite = others.joined(separator: " ")
        }
    }
    private func unblock(_ rule: Rule) {
        let name = rule.destination?.value ?? ""
        let next = SiteRows.neighbour(of: "blocked:" + name, focused: focusedRow.wrappedValue, in: repository)
        if changes.act(tr("Unblock Site"), saying: tr("%@ unblocked", name), { try repository.delete(ruleIDs: [rule.id]) }) {
            focusedRow.wrappedValue = next
        }
    }
}
