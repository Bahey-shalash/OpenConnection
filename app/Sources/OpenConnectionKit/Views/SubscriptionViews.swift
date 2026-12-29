import SwiftUI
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CategoryHeader(
                title: "Online Lists",
                subtitle: SubscriptionPresentation.listCountText(mirror.status.subscriptions.count),
                symbol: "arrow.down.circle", tint: .teal)
            HStack {
                Text("The background service downloads each list over HTTPS and keeps its group up to date.").foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    Task { await mirror.refreshSubscriptions() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }.disabled(!mirror.isRemote)
                Button {
                    showAdd = true
                } label: {
                    Label("Add List from the Web…", systemImage: "plus")
                }.buttonStyle(.borderedProminent).disabled(!mirror.isRemote || settingsStore.editingLocked)
            }
            if !mirror.isRemote {
                Banner(
                    text: "Connect the background service to add lists from the web. Until then blocklist files can still be imported by hand.", tint: .orange)
            }
            if let copy = mirror.status.unreadableSubscriptionStore {
                Banner(
                    text: tr(
                        """
                        The list of online lists could not be read, so it was kept as %@ and this one started empty. The rules of your lists stay in force but \
                        no longer update. Add the lists again to keep them up to date.
                        """, copy), tint: .orange)
            }
            if let m = mirror.syncMessage { Banner(text: m) }
            if let message = commands.message { Banner(text: message, tint: .blue) }
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(mirror.status.subscriptions, id: \.descriptor.id) { info in row(info) }
                    suggested
                }.frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .padding(Theme.Spacing.pt20).navigationTitle("Online Lists")
        .sheet(isPresented: $showAdd) { AddSubscriptionSheet(url: navigator.pendingSubscriptionURL?.absoluteString ?? "") }
        .onAppear { if navigator.pendingSubscriptionURL != nil { showAdd = true } }
        .confirmationDialog(
            "Remove \(removing.map { repository.groupName($0.descriptor.groupID) } ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
        ) {
            if let info = removing {
                Button("Remove and Delete \(info.ruleCount) Rules", role: .destructive) { run { try await mirror.removeSubscription(info, deleteRules: true) } }
                Button("Remove, Keep Rules as Ordinary Rules") { run { try await mirror.removeSubscription(info, deleteRules: false) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text("The list stops updating. You choose whether its entries stay.")
        }
    }

    /// Public lists offered as one-click subscriptions. Nothing is downloaded until Subscribe is pressed.
    private var suggested: some View {
        ToolCard(title: "Suggested Public Lists") {
            if mirror.status.subscriptions.isEmpty {
                Text("No lists from the web yet. These public lists are a good start; each one is downloaded over HTTPS and kept up to date.").font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(BuiltInBlocklists.suggestedSubscriptions) { item in
                let subscribed = mirror.status.subscriptions.contains { $0.descriptor.url == item.url }
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.white).frame(width: 28, height: 28).background(
                        Color.indigo.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name).font(.callout.weight(.semibold)).lineLimit(1)
                        Text(verbatim: tr(item.summary)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if subscribed {
                        Label("Added", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(Theme.allow)
                    } else {
                        Button("Add") { run { _ = try await mirror.addSubscription(url: item.url, name: item.name, kind: .blocklist) } }.disabled(
                            !mirror.isRemote || settingsStore.editingLocked)
                    }
                }
            }
            ToolNote("Built-in telemetry lists are already on this Mac; they live in the Blocklists section of the sidebar.")
        }
    }

    private func phaseTint(_ info: SubscriptionInfo) -> Color {
        switch SubscriptionPresentation.tone(info) {
        case .failing: Theme.deny
        case .healthy: Theme.allow
        case .quiet: .secondary
        }
    }

    @ViewBuilder private func row(_ info: SubscriptionInfo) -> some View {
        ToolCard {
            HStack(spacing: 10) {
                Image(systemName: info.descriptor.kind == .blocklist ? "hand.raised.fill" : "folder.fill").font(
                    .system(size: Theme.FontSize.pt15, weight: .semibold)
                )
                .foregroundStyle(.white)
                .frame(width: 32, height: 32).background(
                    (info.descriptor.kind == .blocklist ? Color.indigo : Color.blue).gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: repository.groupName(info.descriptor.groupID)).font(.headline).lineLimit(1)
                    Text(verbatim: info.descriptor.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 8)
                PillBadge(text: tr(SubscriptionText.phase(info)), tint: phaseTint(info))
                Toggle(
                    "Active", isOn: Binding(get: { info.descriptor.active }, set: { on in run { try await mirror.setSubscriptionActive(info, active: on) } })
                )
                .toggleStyle(.switch).labelsHidden()
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 2) {
                GridRow {
                    Text("Rules").foregroundStyle(.secondary)
                    Text(verbatim: SubscriptionPresentation.rulesText(info))
                }
                GridRow {
                    Text("Last success").foregroundStyle(.secondary)
                    Text(verbatim: SubscriptionPresentation.lastSuccessText(info))
                }
                GridRow {
                    Text("Next update").foregroundStyle(.secondary)
                    Text(verbatim: SubscriptionPresentation.nextUpdateText(info))
                }
                GridRow {
                    Text("Schedule").foregroundStyle(.secondary)
                    schedulePicker(info)
                }
                if let counts = Optional(SubscriptionText.parseCounts(info)), !counts.isEmpty {
                    GridRow {
                        Text("Parsed").foregroundStyle(.secondary)
                        Text(verbatim: counts.joined(separator: " · "))
                    }
                }
                if info.descriptor.disableNewAllowRules {
                    GridRow {
                        Text("Review").foregroundStyle(.secondary)
                        Text("New allow rules arrive disabled.")
                    }
                }
            }.font(.callout)
            if let e = info.lastError { Banner(text: tr("Last update failed: %@", e)) }
            HStack {
                Button("Update Now") { run(update: info, force: false) }
                Button("Update Without Cache") { run(update: info, force: true) }
                Spacer()
                if commands.isBusy(info) { ProgressView().controlSize(.small) }
                Button("Remove…", role: .destructive) { removing = info }
            }.disabled(commands.isBusy(info))
        }
    }

    /// Only When I Ask, Weekly or Monthly. A list saved with another interval shows it until a new one is picked.
    private func schedulePicker(_ info: SubscriptionInfo) -> some View {
        let seconds = info.descriptor.updateIntervalSeconds
        return Picker(
            "Schedule",
            selection: Binding(
                get: { seconds },
                set: { picked in
                    guard let interval = SubscriptionInterval(rawValue: picked) else { return }
                    run { try await mirror.setSubscriptionSchedule(info, interval) }
                })
        ) {
            ForEach(SubscriptionInterval.allCases) { Text($0.title).tag($0.rawValue) }
            if SubscriptionInterval(rawValue: seconds) == nil { Text(verbatim: SubscriptionPresentation.customIntervalText(seconds: seconds)).tag(seconds) }
        }.labelsHidden().fixedSize()
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { await commands.run(work) }
    }
    private func run(update info: SubscriptionInfo, force: Bool) {
        Task { await commands.update(info) { try await mirror.updateSubscription(info, force: force) } }
    }
}

struct AddSubscriptionSheet: View {
    @Environment(Navigator.self) private var navigator
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(\.dismiss) private var dismiss
    @State var url = ""
    @State private var name = ""
    @State private var kind: SubscriptionKindWire = .blocklist
    @State private var interval: SubscriptionInterval = .manual
    @State private var disableAllow = true
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        Form {
            Picker("Kind", selection: $kind) {
                Text("Blocklist").tag(SubscriptionKindWire.blocklist)
                Text("Rule group").tag(SubscriptionKindWire.ruleGroup)
            }.pickerStyle(.segmented)
            TextField("Address (https)", text: $url, prompt: Text(verbatim: "https://example.com/list.txt"))
            TextField("Name", text: $name)
            Picker("Update", selection: $interval) { ForEach(SubscriptionInterval.allCases) { Text($0.title).tag($0) } }
            Text(
                verbatim: tr(
                    """
                    The list is downloaded from its address when you add it, and again only when you choose Update Now or on the schedule you pick. Each \
                    download contacts that server.
                    """
                )
            ).font(.caption).foregroundStyle(.secondary)
            Toggle("Disable new allow rules so I can review them", isOn: $disableAllow)
            Text(
                kind == .blocklist
                    ? "Blocklists only block. Supported formats: plain domain lists, hosts files, Adblock-style domain rules and address lists."
                    : "A rule group can hold allow, block and ask rules."
            ).font(.caption).foregroundStyle(.secondary)
            if let error {
                Label {
                    Text(verbatim: error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }.foregroundStyle(Theme.deny).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "Adding…" : "Add List") {
                    navigator.pendingSubscriptionURL = nil
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            _ = try await mirror.addSubscription(url: url, name: name, kind: kind, interval: interval, disableNewAllowRules: disableAllow)
                            dismiss()
                        } catch { self.error = String(describing: error) }
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                    busy || url.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.formStyle(.grouped).frame(width: 480).padding()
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
                if let e = info.lastError { Text("Last update failed: \(e)").font(.caption).foregroundStyle(.red) }
            }
        }
    }
}
