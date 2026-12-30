import SwiftUI
import PolicyCore

/// "Blocked Lately": what was stopped, with the way to let it through.
struct StoppedSitesCard: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(HomeModel.self) private var home
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    private let page: BlockingPageState
    private let changes: BlockingChanges
    /// Stopped sites allowed here just now, whose word still turns into "Allowed".
    @State private var justAllowed: Set<String> = []

    init(page: BlockingPageState) {
        self.page = page
        changes = BlockingChanges(page: page)
    }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        let top = dns.topBlocked.prefix(6)
        let blocked = home.blockedLately(limit: 6)
        let allowedNames = Set(repository.allowedSites.map(\.name))
        return PageCard("Blocked Lately") {
            if top.isEmpty && blocked.isEmpty { NothingBlockedRow() }
            ForEach(blocked) { c in
                HStack(spacing: 8) {
                    AppAndPlace(path: c.processPath, place: c.displayHost)
                    Spacer(minLength: 8)
                    WhyButton(connection: c)
                    AllowMenu(connection: c)
                }
                .contentShape(Rectangle()).carries(.site(c.displayHost))
                .contextMenu { actions(c.displayHost) }
            }
            ForEach(top, id: \.name) { lookup($0.name, count: $0.count, allowed: allowedNames.contains($0.name.lowercased())) }
        }
    }
    @ViewBuilder private func actions(_ name: String) -> some View {
        Button("Copy") { Pasteboard.copy(name) }
        Button("Allow Anyway") { changes.allowInstead([name]) }.disabled(locked || IPAddressSyntax.isValid(name))
        Button("Block for Every App") { changes.block(SiteEntry.host(in: name).map { [$0] } ?? []) }.disabled(locked || SiteEntry.host(in: name) == nil)
    }
    private func allow(_ name: String, until end: Date?) {
        justAllowed.insert(name)
        if changes.act(tr("Allow Site"), saying: tr("%@ allowed", name), { try repository.allowSite(name, until: end) }) {
            changes.showAllowed([name.lowercased()])
        }
    }
    /// A site the DNS stopped looking up.
    private func lookup(_ name: String, count: Int, allowed: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle).help(name)
                Text(verbatim: tr("looked up %lld times", count: count)).font(.callout).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if allowed {
                AllowedWord(turns: justAllowed.contains(name))
            } else {
                Menu("Allow") {
                    Button("For an Hour") { allow(name, until: repository.now.addingTimeInterval(3_600)) }
                    Button("Always") { allow(name, until: nil) }
                }
                .menuStyle(.button).fixedSize().disabled(locked).named(tr("Allow"), for: name)
                .help("The lists no longer block this site. Your own rules still count.")
            }
        }
        .contentShape(Rectangle()).carries(.site(name))
        .contextMenu { actions(name) }
    }
}

/// "Allowed" where the "Allow" button stood. Right after the click the one word turns into the other.
private struct AllowedWord: View {
    let turns: Bool
    @State private var word: String?
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
            MorphingText(word ?? (turns ? tr("Allow") : tr("Allowed")))
        }
        .font(.callout.weight(.medium)).foregroundStyle(Theme.allow).motion(.word, value: word)
        .onAppear { word = tr("Allowed") }
    }
}
