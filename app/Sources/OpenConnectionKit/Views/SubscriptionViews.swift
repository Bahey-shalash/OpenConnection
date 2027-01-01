import SwiftUI
import PolicyCore
import PolicyWire

/// Rule groups and blocklists that the policy service downloads and refreshes on a schedule.
struct SubscriptionsView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    /// The sheet that adds a list, and the address it starts with.
    @State private var adding: NewList?
    @State private var removing: SubscriptionInfo?
    @State private var commands = SubscriptionCommands()
    /// The list that was just added: it lights up and scrolls into view.
    @State private var fresh: String?

    private struct NewList: Identifiable {
        let id = UUID()
        var url = ""
    }

    /// How many lists are kept up to date; nothing while there is none.
    private var subtitle: String {
        let count = mirror.status.subscriptions.count
        return count == 0 ? "" : SubscriptionPresentation.listCountText(count)
    }

    var body: some View {
        ScrollViewReader { scroll in
            page
                .onChange(of: mirror.status.subscriptions.map(\.descriptor.id)) { old, new in
                    if let added = new.first(where: { !old.contains($0) }) { Motion.run(.lively) { fresh = added } }
                }
                .task(id: fresh) {
                    guard let fresh else { return }
                    Motion.run(.standard) { scroll.scrollTo(fresh, anchor: .center) }
                    guard await Linger.onNewRow() else { return }
                    Motion.run(.standard) { self.fresh = nil }
                }
        }
    }

    /// Where this page was come to from, and the way back.
    private var back: some View {
        Button {
            navigator.open(.blocklists)
        } label: {
            Label("Blocking", systemImage: "chevron.backward")
        }
        .buttonStyle(.link).accessibilityLabel("Back to Blocking")
    }
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Lists that others keep up to date. Each one is downloaded again on a schedule, so it stays current without you.")
                .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                adding = NewList()
            } label: {
                Label("Add Online List…", systemImage: "plus")
            }.buttonStyle(.borderedProminent).disabled(!mirror.isRemote || settingsStore.editingLocked)
        }
    }
    @ViewBuilder private var banners: some View {
        if !mirror.isRemote {
            Banner(
                text: "Connect the background service to add lists from the web. Until then you can import list files on the Blocking page.")
        }
        if let copy = mirror.status.unreadableSubscriptionStore {
            Banner(
                text: tr(
                    """
                    The list of online lists could not be read, so it was kept as %@ and this one started empty. The rules of your lists \
                    stay in force but no longer update. Add the lists again to keep them up to date.
                    """, copy))
        }
        if let m = mirror.syncMessage { Banner(text: m).spoken(tr(m)) }
    }

    /// One card for each list; the one just added lights up.
    private var cards: some View {
        ForEach(mirror.status.subscriptions, id: \.descriptor.id) { info in
            SubscriptionCard(info: info, commands: commands) { removing = info }.overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.pt12).strokeBorder(Color.accentColor, lineWidth: 2)
                    .opacity(fresh == info.descriptor.id ? 1 : 0).allowsHitTesting(false)
            }
            .id(info.descriptor.id).transition(.card)
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                back
                header
                banners
                cards
                SuggestedListsCard(commands: commands)
            }
            .motion(.standard, value: mirror.status.subscriptions.map(\.descriptor.id))
            .motion(.standard, value: commands.results)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .alive()
        .navigationTitle("Online Lists")
        .navigationSubtitle(subtitle)
        // Pushed changes keep the lists current; this covers what was missed while the page was closed.
        .task { await mirror.refreshSubscriptions() }
        .takes(
            "Add as a List", accepting: [], isOff: settingsStore.editingLocked,
            address: AddressDrop(matches: { _ in true }, take: { adding = NewList(url: $0.absoluteString) }), { _ in }
        )
        // An address from a link is offered once, also while the page is open already. A second link starts the sheet again.
        .sheet(item: $adding, onDismiss: { navigator.pendingSubscriptionURL = nil }) { new in NewBlocklistSheet(url: new.url) { _ in } }
        .onChange(of: navigator.pendingSubscriptionURL, initial: true) {
            if let url = navigator.pendingSubscriptionURL { adding = NewList(url: url.absoluteString) }
        }
        .confirmationDialog(
            "Remove \(removing.map { repository.groupName($0.descriptor.groupID) } ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
        ) {
            if let info = removing {
                ListRemovalChoices(info: info) { all in
                    run(info.descriptor.id) { try await mirror.removeSubscription(info, deleteRules: all) }
                }
            }
        } message: {
            if let info = removing { Text(verbatim: ListRemovalChoices.message(info)) }
        }
    }

    private func run(_ key: String, _ work: @escaping () async throws -> Void) {
        Task { await commands.run(key, work) }
    }
}

/// The answers when a list from the web is about to be removed, the same on Blocking and on Online Lists.
struct ListRemovalChoices: View {
    let info: SubscriptionInfo
    let remove: (_ withRules: Bool) -> Void

    static func message(_ info: SubscriptionInfo) -> String {
        if info.ruleCount == 0 { return tr("The list is empty and stops updating.") }
        return info.descriptor.kind == .blocklist
            ? tr("The list stops updating. You choose whether its sites stay blocked.") : tr("The list stops updating. You choose whether its rules stay.")
    }
    var body: some View {
        if info.ruleCount == 0 {
            Button("Remove", role: .destructive) { remove(true) }
        } else if info.descriptor.kind == .blocklist {
            Button("Remove List and Its \(info.ruleCount) Sites", role: .destructive) { remove(true) }
            Button("Remove List, Keep Sites Blocked") { remove(false) }
        } else {
            Button("Remove List and Its \(info.ruleCount) Rules", role: .destructive) { remove(true) }
            Button("Remove List, Keep Rules") { remove(false) }
        }
        Button("Cancel", role: .cancel) {}
    }
}

/// Subscription state shown above a group's or blocklist's rules.
struct SubscriptionStatusLine: View {
    @Environment(ConfigurationMirror.self) private var mirror
    let groupID: String
    var body: some View {
        if let info = mirror.subscription(forGroup: groupID) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: SubscriptionPresentation.statusLine(info)).font(.caption).foregroundStyle(.secondary)
                if let counts = Optional(SubscriptionText.parseCounts(info)), !counts.isEmpty {
                    Text(counts.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                }
                if let e = info.shownError { Text("Last update failed: \(e)").font(.caption).foregroundStyle(Theme.deny) }
            }
        }
    }
}
