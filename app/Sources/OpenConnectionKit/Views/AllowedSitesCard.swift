import SwiftUI
import PolicyCore

/// "Allowed Anyway": the sites the lists leave alone.
struct AllowedSitesCard: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    private let page: BlockingPageState
    let focusedRow: FocusState<String?>.Binding
    /// Opens the sheet that allows a site.
    let add: () -> Void
    private let changes: BlockingChanges

    init(page: BlockingPageState, focusedRow: FocusState<String?>.Binding, add: @escaping () -> Void) {
        self.page = page
        changes = BlockingChanges(page: page)
        self.focusedRow = focusedRow
        self.add = add
    }
    private var locked: Bool { settingsStore.editingLocked }
    /// Without a blocklist there is nothing to leave a site out of.
    private var cannotAdd: Bool { locked || repository.blocklists.isEmpty }

    var body: some View {
        let sites = repository.allowedSites
        return PageCard("Allowed Anyway") {
            Button("Add…", action: add).disabled(cannotAdd).named(tr("Add…"), for: tr("Allowed Anyway"))
        } content: {
            if sites.isEmpty { EmptyRow("A list can block a site by mistake. Allow it here, and the lists leave it alone. Your own rules still count.") }
            ForEach(sites) { siteLine($0) }
        }
        .takes("Allow Anyway", accepting: [.site], own: .allowed, isOff: cannotAdd) { items in
            let names = items.flatMap(\.sites).compactMap(SiteEntry.host)
            changes.allowInstead(names)
        }
        // A site allowed in the sheet, or brought back by Undo, lights up too.
        .onChange(of: repository.allowedSites.map(\.id)) { old, new in
            let added = new.filter { !old.contains($0) }
            if !added.isEmpty { page.show(added.map { "allowed:" + $0 }) }
        }
    }
    private func remove(_ site: AllowedSite) {
        let next = SiteRows.neighbour(of: "allowed:" + site.id, focused: focusedRow.wrappedValue, in: repository)
        if changes.act(tr("Remove Allowed Site"), saying: tr("The lists apply to %@ again", site.name), { try repository.removeAllowedSite(site) }) {
            focusedRow.wrappedValue = next
        }
    }
    private func detail(_ site: AllowedSite) -> String {
        var parts: [String] = []
        if site.includesSubdomains { parts.append(tr("and everything under it")) }
        if site.lists.count < repository.blocklists.count {
            parts.append(tr("only in %@", site.lists.map(repository.groupName).joined(separator: ", ")))
        }
        if let profiles = site.profiles {
            let names = profiles.map { id in repository.profiles.first { $0.id == id }?.name ?? id }
            parts.append(tr("while %@ is in use", names.joined(separator: ", ")))
        }
        parts.append(site.expiresAt.map { tr("until %@", $0.formatted(date: .abbreviated, time: .shortened)) } ?? tr("until you remove it"))
        return parts.joined(separator: " · ")
    }
    private func siteLine(_ site: AllowedSite) -> some View {
        let row = "allowed:" + site.id
        return HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: site.name).lineLimit(1).truncationMode(.middle).help(site.name)
                Text(verbatim: detail(site)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Remove") { remove(site) }.controlSize(.small).disabled(locked).help("The lists apply to this site again")
                .named(tr("Remove"), for: site.name)
        }
        .siteRow(row, mark: .allowed, focus: focusedRow, lit: page.lit.contains(row), name: site.name, delete: locked ? nil : { remove(site) }) { down in
            focusedRow.wrappedValue = SiteRows.step(from: focusedRow.wrappedValue, down: down, in: repository)
        }
        .contextMenu {
            Button("Copy") { Pasteboard.copy(site.name) }
            Button("Block for Every App") { changes.block([site.name]) }.disabled(locked)
            Button("Remove") { remove(site) }.disabled(locked)
        }
        .id(row)
    }
}
