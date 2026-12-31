import SwiftUI
import PolicyCore
import PolicyWire

/// Rule groups and blocklists that the policy service downloads and refreshes on a schedule.
struct SubscriptionsView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @State private var showAdd = false
    @State private var removing: SubscriptionInfo?
    @State private var commands = SubscriptionCommands()
    @State private var refreshing = false
    /// The list that was just added: it lights up and scrolls into view.
    @State private var fresh: String?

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

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Lists that others keep up to date. Each one is downloaded again on a schedule, so it stays current without you.")
                .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if refreshing { ProgressView().controlSize(.small) }
            Button {
                Task {
                    refreshing = true
                    await mirror.refreshSubscriptions()
                    refreshing = false
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }.disabled(!mirror.isRemote || refreshing)
            Button {
                showAdd = true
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

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                banners
                ForEach(mirror.status.subscriptions, id: \.descriptor.id) { info in
                    SubscriptionCard(info: info, commands: commands) { removing = info }.overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.pt12).strokeBorder(Color.accentColor, lineWidth: 2)
                            .opacity(fresh == info.descriptor.id ? 1 : 0).allowsHitTesting(false)
                    }
                    .id(info.descriptor.id).transition(.card)
                }
                SuggestedListsCard(commands: commands)
            }
            .motion(.standard, value: mirror.status.subscriptions.map(\.descriptor.id))
            .motion(.standard, value: commands.results)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .alive()
        .navigationTitle("Online Lists")
        .navigationSubtitle(subtitle)
        // An address from a link is offered once, also while the page is open already. A second link starts the sheet again.
        .sheet(isPresented: $showAdd, onDismiss: { navigator.pendingSubscriptionURL = nil }) {
            AddSubscriptionSheet(url: navigator.pendingSubscriptionURL?.absoluteString ?? "").id(navigator.pendingSubscriptionURL)
        }
        .onChange(of: navigator.pendingSubscriptionURL, initial: true) { if navigator.pendingSubscriptionURL != nil { showAdd = true } }
        .confirmationDialog(
            "Remove \(removing.map { repository.groupName($0.descriptor.groupID) } ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
        ) {
            if let info = removing {
                Button("Remove and Delete \(info.ruleCount) Rules", role: .destructive) {
                    run(info.descriptor.id) { try await mirror.removeSubscription(info, deleteRules: true) }
                }
                Button("Remove, Keep Rules as Ordinary Rules") { run(info.descriptor.id) { try await mirror.removeSubscription(info, deleteRules: false) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text("The list stops updating. You choose whether its entries stay.")
        }
    }

    private func run(_ key: String, _ work: @escaping () async throws -> Void) {
        Task { await commands.run(key, work) }
    }
}

struct AddSubscriptionSheet: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(\.dismiss) private var dismiss
    @State var url = ""
    @State private var name = ""
    @State private var kind: SubscriptionKindWire = .blocklist
    @State private var interval: SubscriptionInterval = .manual
    @State private var disableAllow = true
    @State private var error: String?
    @State private var busy = false
    @FocusState private var addressFocused: Bool
    var body: some View {
        SheetPage(
            "Add an Online List", help: .blocklist,
            text: """
                It is downloaded when you add it, then on the schedule you pick. Each download contacts the site that offers the list.
                """, problem: error ?? invalid, width: 500
        ) {
            CardSection {
                RowField("Web address", prompt: "https://example.com/list.txt", text: $url).focused($addressFocused)
                RowField("Name", text: $name)
                ValueRow("Update") {
                    Picker("Update", selection: $interval) { ForEach(SubscriptionInterval.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                }
                ValueRow("Kind") {
                    Picker("Kind", selection: $kind.moving(.standard)) {
                        Text("Blocklist").tag(SubscriptionKindWire.blocklist)
                        Text("Rule group").tag(SubscriptionKindWire.ruleGroup)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if kind == .ruleGroup { RowSwitch("Let me review new allow rules first", isOn: $disableAllow) }
            }
            Note(
                kind == .blocklist
                    ? "A blocklist can only block. It may be a plain list of sites, a hosts file, Adblock-style site rules or a list of addresses."
                    : "A rule group can hold allow, block and ask rules.")
        } buttons: {
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(busy ? "Adding…" : "Add Online List", action: add).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                busy || url.isEmpty || invalid != nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { addressFocused = true }
        .onChange(of: url + name) { error = nil }
    }
    /// Said while the person types. An address that is only begun is not wrong yet.
    private var invalid: String? {
        let address = url.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !"https://".hasPrefix(address.lowercased()) else { return nil }
        return (try? BlocklistParser.validateSubscriptionURL(address)) == nil ? tr("The address must use HTTPS and carry no credentials or fragment.") : nil
    }
    private func add() {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await mirror.addSubscription(url: url, name: name, kind: kind, interval: interval, disableNewAllowRules: disableAllow)
                dismiss()
            } catch { self.error = errorText(error) }
        }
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
                if let e = info.lastError { Text("Last update failed: \(e)").font(.caption).foregroundStyle(Theme.deny) }
            }
        }
    }
}
