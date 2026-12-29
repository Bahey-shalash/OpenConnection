import SwiftUI
import PolicyCore
import PolicyWire

/// What nobody on this Mac may talk to: the lists other people keep, the sites added here, and what they stopped. The Mac's "no-no list".
struct BlockingView: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(HomeModel.self) private var home
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ActivationModel.self) private var activation
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    var open: (MainDestination) -> Void
    var addList: (_ name: String, _ url: String) -> Void
    @State private var problem: String?
    @State private var newSite = ""
    @State private var addingException = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                HStack(alignment: .top, spacing: 22) {
                    lists.frame(maxWidth: .infinity)
                    VStack(spacing: 22) {
                        mySites
                        allowed
                        stopped
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .motion(.standard, value: arrangement)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.wide).frame(maxWidth: .infinity)
        }
        .navigationTitle("Blocking")
        .errorAlert($problem)
        .sheet(isPresented: $addingException) { AllowedSiteSheet() }
        .task {
            monitor.feed.watch()
            await dns.acquire()
        }
        .onDisappear {
            monitor.feed.unwatch()
            Task { await dns.release() }
        }
    }

    /// What stands on the page. A row that comes or goes is seen moving; the figures in the rows are not part of it.
    private var arrangement: [String] {
        listGroups.map(\.id) + myRules.map(\.id) + repository.allowedSites.map { "allowed:" + $0.name } + [String(activation.state(.dnsProxy).isActive)]
    }

    // MARK: the day in one line

    private var header: some View {
        let on = settingsStore.settings.dns.dnsBlocking
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: headline).font(.title2.weight(.bold)).contentTransition(.numericText()).motion(.quick, value: monitor.feed.daily.denied)
                    .accessibilityAddTraits(.isHeader)
                Text("Ads, trackers and sites on these lists are blocked for every app on this Mac.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if on, !activation.state(.dnsProxy).isActive {
                HStack(spacing: 8) {
                    Label("Some sites can still get through, because one part of OpenConnection is not running.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.ask)
                    Spacer(minLength: 8)
                    Button("Fix It…") { open(.status(.components)) }
                }
                .font(.callout)
            }
        }
        .padding(Theme.Spacing.pt20).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
    }
    private var headline: String { tr("%lld connections blocked in the last 24 hours", count: monitor.feed.daily.denied) }

    // MARK: lists

    private var listGroups: [RuleGroup] {
        repository.blocklists.filter { repository.groupMetadata[$0.id]?.name != RuleRepository.myBlocklistName }
    }
    private var lists: some View {
        PageCard("Lists") {
            addMenu
        } content: {
            if listGroups.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    EmptyRow("Lists name the sites that track you. Start with the ones that come with OpenConnection.")
                    Button("Add the Built-in Lists") { act { try repository.installMissingBuiltInBlocklists() } }.disabled(settingsStore.editingLocked)
                }
            }
            ForEach(listGroups, id: \.id) { listRow($0).transition(.card) }
        }
    }
    private var addMenu: some View {
        Menu("Add List") {
            let missing = BuiltInBlocklists.catalogue.filter { repository.builtInGroup($0.id) == nil }
            if !missing.isEmpty {
                Section("Comes with OpenConnection") { ForEach(missing) { item in Button(tr(item.name)) { act { _ = try repository.installBuiltIn(item) } } } }
            }
            Section("From the Web, Kept Up to Date") {
                ForEach(BuiltInBlocklists.suggestedSubscriptions) { s in Button(s.name) { addList(s.name, s.url) } }
                Button("Another Web Address…") { addList("", "") }
            }
            Divider()
            Button("Manage Web Lists…") { open(.subscriptions()) }
        }
        .fixedSize().disabled(settingsStore.editingLocked)
    }
    private func listRow(_ g: RuleGroup) -> some View {
        let meta = repository.groupMetadata[g.id]
        let sub = mirror.subscription(forGroup: g.id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: shortName(g)).fontWeight(.medium).foregroundStyle(g.enabled ? .primary : .secondary).lineLimit(1)
                if let problem = sub?.lastError {
                    Text(verbatim: tr("Could not update: %@", problem)).font(.callout).foregroundStyle(Theme.deny).lineLimit(2)
                } else {
                    Text(verbatim: listDetail(g, updated: sub?.lastSuccess)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    if let about = meta?.details, !about.isEmpty {
                        Text(verbatim: about).font(.callout).foregroundStyle(.secondary).lineLimit(2).help(Text(verbatim: about))
                    }
                }
            }
            Spacer(minLength: 8)
            listMenu(g, subscription: sub)
            Toggle(shortName(g), isOn: Binding(get: { g.enabled }, set: { on in act { try repository.setGroupEnabled(on, groupID: g.id) } }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(settingsStore.editingLocked)
        }
        .accessibilityElement(children: .contain)
    }
    private func listMenu(_ g: RuleGroup, subscription: SubscriptionInfo?) -> some View {
        Menu {
            Button("Show Entries") { open(.rules(.blocklist(g.id))) }
            if let sub = subscription {
                Button("Update Now") {
                    Task {
                        do { _ = try await mirror.updateSubscription(sub, force: false) } catch { problem = errorText(error) }
                    }
                }.disabled(settingsStore.editingLocked)
            }
            if !repository.profiles.isEmpty {
                Section("Applies In") {
                    ForEach(repository.profiles, id: \.id) { p in
                        Toggle(
                            p.name,
                            isOn: Binding(
                                get: { repository.group(g.id, appliesIn: p.id) },
                                set: { on in act { try repository.setGroup(g.id, disabled: !on, inProfile: p.id) } }))
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(Text(verbatim: tr("More for %@", shortName(g))))
    }
    /// The list's name without the "Telemetry · " that sorts the built-in ones together elsewhere.
    private func shortName(_ g: RuleGroup) -> String {
        let name = repository.groupName(g.id)
        let prefix = tr("Telemetry") + " · "
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
    }
    private func listDetail(_ g: RuleGroup, updated: Date?) -> String {
        var parts = [tr("%lld sites", count: repository.rules(inGroup: g.id).count)]
        if let updated { parts.append(tr("updated %@", updated.formatted(.relative(presentation: .named)))) }
        let off = (g.disabledInProfiles ?? []).compactMap { id in repository.profiles.first { $0.id == id }?.name }
        if !off.isEmpty { parts.append(tr("off in %@", off.joined(separator: ", "))) }
        return parts.joined(separator: " · ")
    }

    // MARK: my own sites

    private var myRules: [Rule] {
        guard let g = repository.blocklists.first(where: { repository.groupMetadata[$0.id]?.name == RuleRepository.myBlocklistName }) else { return [] }
        return repository.rules(inGroup: g.id).sorted { ($0.destination?.value ?? "") < ($1.destination?.value ?? "") }
    }
    private var mySites: some View {
        PageCard("Sites You Blocked") {
            HStack(spacing: 8) {
                TextField("Site to block", text: $newSite, prompt: Text(verbatim: "ads.example.com")).textFieldStyle(.roundedBorder).onSubmit(blockSite)
                Button("Block", action: blockSite).disabled(site == nil || settingsStore.editingLocked)
            }
            EmptyRow("Blocks the site and everything under it, for every app. Connections that are already open end too.")
            ForEach(myRules, id: \.id) { rule in
                HStack {
                    Text(verbatim: rule.destination?.value ?? "").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Unblock") { act { try repository.delete(ruleIDs: [rule.id]) } }.controlSize(.small).disabled(settingsStore.editingLocked)
                }
            }
        }
    }
    /// The server named in the field: people paste whole web addresses.
    private var site: String? { SiteEntry.host(in: newSite) }
    private func blockSite() {
        guard let site else { return }
        act {
            try repository.blockSite(site)
            newSite = ""
        }
    }

    // MARK: allowed anyway

    private var allowed: some View {
        let sites = repository.allowedSites
        return PageCard("Allowed Anyway") {
            Button("Add…") { addingException = true }.disabled(settingsStore.editingLocked || repository.blocklists.isEmpty)
        } content: {
            if sites.isEmpty { EmptyRow("A list can block a site by mistake. Allow it here, and the lists leave it alone. Your own rules still count.") }
            ForEach(sites) { site in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: site.name).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: detail(site)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Remove") { act { try repository.removeAllowedSite(site) } }.controlSize(.small).disabled(settingsStore.editingLocked)
                        .help("The lists block this site again")
                }
            }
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

    // MARK: what was stopped

    private var stopped: some View {
        let top = dns.topBlocked.prefix(6)
        let blocked = home.blockedLately(limit: 6)
        return PageCard("Blocked Lately") {
            if top.isEmpty && blocked.isEmpty { EmptyRow("Nothing was blocked in the last 24 hours.") }
            ForEach(blocked) { c in
                HStack(spacing: 8) {
                    AppAndPlace(path: c.processPath, place: c.displayHost)
                    Spacer(minLength: 8)
                    WhyButton(connection: c)
                    AllowMenu(connection: c)
                }
            }
            ForEach(top, id: \.name) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: tr("looked up %lld times", count: item.count)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Menu("Allow") {
                        Button("For an Hour") { allow(item.name, until: repository.now.addingTimeInterval(3_600)) }
                        Button("Always") { allow(item.name, until: nil) }
                    }
                    .menuStyle(.button).fixedSize().disabled(settingsStore.editingLocked)
                    .help("The lists no longer block this site. Your own rules still count.")
                }
            }
        }
    }
    private func allow(_ name: String, until end: Date?) { act { try repository.allowSite(name, until: end) } }
    private func act(_ change: () throws -> Void) {
        do {
            try change()
            simulation.refresh()
        } catch { problem = errorText(error) }
    }
}
