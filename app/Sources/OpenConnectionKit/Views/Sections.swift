import SwiftUI
import PolicyCore
import PolicyWire

// The main window's sections after the redesign (design/DESIGN.md): one window, a sidebar of at most two levels, and the
// app-wide state (filter, mode, profile, Block All) in the toolbar of every section.

/// Short names for the operation mode, for the toolbar: what happens to a connection that no rule covers.
extension OperationMode {
    var shortTitle: String {
        switch self {
        case .interactive: tr("Ask")
        case .silentAllow: tr("Allow")
        case .silentDeny: tr("Block")
        }
    }
}

// MARK: Rules with a scope bar

/// Rules with the categories as a scope bar instead of sidebar rows (sidebars show at most two levels).
struct RulesSection: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Binding var scope: RuleSidebarItem
    /// Search text asked for from elsewhere, for the rules list to take.
    @Binding var searchRequest: String?
    var newGroup: () -> Void
    private static let primary: [RuleSidebarItem] = [.all, .active, .denied, .temporary, .recentlyUsed, .unapproved]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Self.primary) { item in scopeButton(item) }
                Menu {
                    Button(RuleSidebarItem.recentChanges.title) { scope = .recentChanges }
                    Section("Rule Groups") {
                        ForEach(repository.ruleGroups, id: \.id) { g in Button(repository.groupName(g.id)) { scope = .group(g.id) } }
                        Button("New Rule Group…", action: newGroup).disabled(settingsStore.editingLocked)
                    }
                    Section("Review") {
                        ForEach(MaintenanceKind.allCases) { k in Button(RuleSidebarItem.maintenance(k).title) { scope = .maintenance(k) } }
                    }
                    Section("Suggestions from Alerts") {
                        ForEach(SuggestionKind.allCases) { k in Button(RuleSidebarItem.suggestion(k).title) { scope = .suggestion(k) } }
                    }
                } label: {
                    Text(Self.primary.contains(scope) ? tr("More") : scope.title)
                }
                .menuStyle(.button).fixedSize().help("Rule groups, recent changes and rules to review")
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            RulesContentView(item: scope, embedded: true, searchRequest: $searchRequest).id(scope)
        }
    }
    private func scopeButton(_ item: RuleSidebarItem) -> some View {
        let on = scope == item
        return Button {
            scope = item
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: item.title)
                Text(verbatim: RuleQuery.count(in: repository, item: item).formatted()).foregroundStyle(on ? .white.opacity(0.8) : .secondary)
            }
            .font(.callout.weight(on ? .semibold : .regular)).padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(on ? .white : .primary)
            .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Theme.panelBackground), in: Capsule())
        }
        .buttonStyle(.plain).help(Text(verbatim: item.explanation)).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Blocklists (with Pi-hole style DNS blocking)

struct BlocklistsPage: View {
    @Environment(DNSDashboardModel.self) private var dns
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ActivationModel.self) private var activation
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    var open: (MainDestination) -> Void
    var addList: (_ name: String, _ url: String) -> Void
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Lists").font(.title3.weight(.semibold))
                            Spacer()
                            addMenu
                        }
                        if repository.blocklists.isEmpty { emptyState }
                        ForEach(repository.blocklists, id: \.id) { listRow($0) }
                    }
                    .frame(minWidth: 420, maxWidth: .infinity, alignment: .topLeading)
                    topBlocked.frame(width: 340)
                }
            }
            .padding(20)
        }
        .navigationTitle("Blocklists")
        .errorAlert($problem)
        .task { await dns.acquire() }
        .onDisappear { Task { await dns.release() } }
    }

    private var header: some View {
        let lists = repository.blocklists
        let on = lists.filter(\.enabled).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Telemetry and tracker blocking").font(.title2.weight(.bold))
                    Text("Names on these lists never resolve on this Mac, for every program, like Pi-hole. Their connections are denied too.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("DNS Blocking", isOn: Bindable(settingsStore).settings.dns.dnsBlocking).toggleStyle(.switch).labelsHidden()
                    .help(
                        settingsStore.settings.dns.dnsBlocking
                            ? "Blocked names get 0.0.0.0. Switch off to only deny their connections." : "Switch on so blocked names do not resolve at all.")
            }
            HStack(spacing: 22) {
                figure("\(monitor.feed.daily.blocked)", tr("connections blocked today"), tint: Theme.deny)
                figure("\(dns.summary?.blockedCount ?? 0)", tr("names blocked in 2 minutes"))
                figure("\(on) / \(lists.count)", tr("lists on"))
            }
            if !activation.state(.dnsProxy).isActive { Banner(text: "The DNS proxy is not running, so names still resolve. Turn it on in Status.") }
        }
        .padding(16).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 14))
    }
    private func figure(_ value: String, _ label: String, tint: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: value).font(.title3.monospacedDigit().weight(.bold)).foregroundStyle(tint)
            Text(verbatim: label).font(.callout).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No blocklists yet. The built-in lists block analytics, crash reporting and vendor telemetry.").foregroundStyle(.secondary)
            Button("Add Built-in Telemetry Lists") { act { try repository.installMissingBuiltInBlocklists() } }.disabled(settingsStore.editingLocked)
        }
    }

    private var addMenu: some View {
        Menu {
            let missing = BuiltInBlocklists.catalogue.filter { repository.builtInGroup($0.id) == nil }
            Section("Built-in Telemetry Lists") {
                ForEach(missing) { item in Button(tr(item.name)) { act { _ = try repository.installBuiltIn(item) } } }
                if missing.isEmpty { Text("All built-in lists are added") }
            }
            Section("Public Lists from the Web (update automatically)") {
                ForEach(BuiltInBlocklists.suggestedSubscriptions) { s in Button(s.name) { addList(s.name, s.url) } }
            }
            Divider()
            Button("List from a Web Address…") { addList("", "") }
            Button("Manage Lists from the Web…") { open(.subscriptions()) }
        } label: {
            Label("Add List", systemImage: "plus")
        }
        .fixedSize().disabled(settingsStore.editingLocked)
    }

    /// Name and description, entry count, where it applies (profiles that switch it off) and the switch.
    private func listRow(_ g: RuleGroup) -> some View {
        let meta = repository.groupMetadata[g.id]
        let off = (g.disabledInProfiles ?? []).compactMap { id in repository.profiles.first { $0.id == id }?.name }
        return HStack(spacing: 12) {
            Image(systemName: meta?.builtInID != nil ? "eye.slash" : "hand.raised").font(.title3).foregroundStyle(g.enabled ? Theme.deny : .secondary).frame(
                width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: repository.groupName(g.id)).font(.body.weight(.semibold)).foregroundStyle(g.enabled ? .primary : .secondary).lineLimit(1)
                Text(verbatim: meta?.details.isEmpty == false ? meta!.details : (meta?.subscriptionURL ?? "")).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                if let sub = mirror.subscription(forGroup: g.id) { onlineStatus(sub) }
            }
            Spacer(minLength: 8)
            Button {
                open(.rules(.blocklist(g.id)))
            } label: {
                Text("\(repository.rules(inGroup: g.id).count) entries")
            }.buttonStyle(.link).font(.callout)
            Menu {
                ForEach(repository.profiles, id: \.id) { p in
                    Toggle(
                        p.name,
                        isOn: Binding(
                            get: { repository.group(g.id, appliesIn: p.id) },
                            set: { on in act { try repository.setGroup(g.id, disabled: !on, inProfile: p.id) } }))
                }
                if repository.profiles.isEmpty { Text("Create a profile to switch this list off in it") }
            } label: {
                Text(off.isEmpty ? tr("Everywhere") : String(format: tr("Off in %@"), off.joined(separator: ", ")))
            }
            .fixedSize().help("Profiles in which this list applies")
            Toggle("Active", isOn: Binding(get: { g.enabled }, set: { on in act { try repository.setGroupEnabled(on, groupID: g.id) } }))
                .toggleStyle(.switch).labelsHidden().disabled(settingsStore.editingLocked)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    /// For a list from the web: when it last updated, or why it could not, and Update Now.
    private func onlineStatus(_ sub: SubscriptionInfo) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            if let problem = sub.lastError {
                Text(verbatim: tr("Could not update:") + " " + problem).font(.caption).foregroundStyle(Theme.deny).lineLimit(1)
            } else {
                Text(
                    verbatim: sub.lastSuccess.map { tr("Updates automatically, last") + " " + $0.formatted(.relative(presentation: .named)) }
                        ?? tr("Updates automatically")
                ).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Button("Update Now") { Task { do { _ = try await mirror.updateSubscription(sub, force: false) } catch { problem = String(describing: error) } } }
                .buttonStyle(.link).font(.caption).disabled(settingsStore.editingLocked)
        }
    }

    private var topBlocked: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Most Blocked Names").font(.title3.weight(.semibold))
            let top = dns.topBlocked
            if top.isEmpty { Text("Nothing blocked in the DNS log read so far.").font(.callout).foregroundStyle(.secondary) }
            ForEach(top.prefix(12), id: \.name) { item in
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.deny).accessibilityHidden(true)
                    Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(item.count)×").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Allow") { allow(item.name) }.controlSize(.small).disabled(settingsStore.editingLocked)
                        .help("Adds a rule that allows this name for every program, so it resolves again")
                }
            }
        }
        .padding(14).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 12))
    }
    private func allow(_ name: String) {
        var r = Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, name))
        r.notes = tr("Allowed from the DNS dashboard.")
        act { _ = try repository.add(r, approved: true) }
    }
    private func act(_ change: () throws -> Void) {
        do {
            try change()
            simulation.refresh()
        } catch { problem = String(describing: error) }
    }
}

// MARK: DNS (dashboard and log in one place)

struct DNSPage: View {
    @State private var tab = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) {
                Text("Dashboard").tag(0)
                Text("Log").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 8)
            Divider()
            if tab == 0 { DNSDashboardView() } else { DNSLogView() }
        }
        .navigationTitle("DNS")
    }
}

// MARK: Profiles

struct ProfilesPage: View {
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    var open: (MainDestination) -> Void
    var newProfile: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Profiles").font(.title2.weight(.bold))
                        Text("A profile adds its own rules and can switch blocklists off while it is active, for example at Work.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        newProfile()
                    } label: {
                        Label("New Profile", systemImage: "plus")
                    }.disabled(settingsStore.editingLocked)
                }
                profileRow(nil)
                ForEach(repository.profiles, id: \.id) { profileRow($0) }
                if repository.profiles.isEmpty { Text("No profiles yet. Rules without a profile apply everywhere.").foregroundStyle(.secondary) }
            }.padding(20)
        }
        .navigationTitle("Profiles")
    }
    private func profileRow(_ p: Profile?) -> some View {
        let active = repository.activeProfileID == p?.id
        return HStack(spacing: 12) {
            Image(systemName: p == nil ? "person.2.crop.square.stack" : (active ? "person.crop.square.fill" : "person.crop.square")).font(.title3)
                .foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: p?.name ?? tr("All Profiles")).font(.body.weight(.semibold))
                Text(
                    verbatim: p.map { String(format: tr("%@ when unknown connections arrive"), $0.mode.shortTitle) }
                        ?? tr("Rules that apply whatever profile is active")
                ).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                open(.rules(.profile(p?.id)))
            } label: {
                Text("\(RuleQuery.count(in: repository, item: .profile(p?.id))) rules")
            }.buttonStyle(.link)
            if let p {
                Toggle("Active", isOn: Binding(get: { active }, set: { on in controls.activateProfile(on ? p.id : nil) })).toggleStyle(.switch).labelsHidden()
                    .disabled(!settingsStore.settings.security.allowProfileSwitching)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: Status (components, service, simulation, alerts queue)

struct StatusPage: View {
    @Binding var tab: StatusTab
    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) {
                Text("Components").tag(StatusTab.components)
                Text("Policy Service").tag(StatusTab.service)
                Text("Simulation").tag(StatusTab.simulation)
                Text("Alert Queue").tag(StatusTab.alerts)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 8)
            Divider()
            switch tab {
            case .components: ActivationView()
            case .service: ServicePanel()
            case .simulation: SimulationView()
            case .alerts: AlertQueueView()
            }
        }
        .navigationTitle("Status")
    }
}
