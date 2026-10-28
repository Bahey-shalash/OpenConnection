import SwiftUI
import PolicyCore
import PolicyService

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

/// Filter switch, mode, profile and Block All, in the toolbar of every section and as menu bar commands.
struct GlobalControls: ToolbarContent {
    @Bindable var model: AppModel
    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 10) {
                Toggle(isOn: $model.filterEnabled) {
                    Label(model.filterEnabled ? "Protected" : "Not Filtering", systemImage: model.filterEnabled ? "checkmark.shield.fill" : "shield.slash")
                }
                .toggleStyle(.switch).controlSize(.small).fixedSize()
                .help(
                    model.filterEnabled
                        ? "Every connection is checked. Switch off to let everything through." : "Nothing is filtered. Switch on to check every connection.")
                Picker("Connections no rule covers", selection: $model.operationMode) {
                    ForEach([OperationMode.interactive, .silentAllow, .silentDeny], id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help(Text(verbatim: tr("Connections no rule covers:") + " " + model.operationMode.detail))
                Menu {
                    Picker("Profile", selection: Binding(get: { model.store.activeProfileID }, set: { model.activateProfile($0) })) {
                        Text("No Profile").tag(String?.none)
                        ForEach(model.store.profiles, id: \.id) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                    }.pickerStyle(.inline)
                } label: {
                    Label(model.activeProfileName, systemImage: "person.crop.square")
                }
                .fixedSize().disabled(model.store.profiles.isEmpty || !model.store.settings.security.allowProfileSwitching)
                .help("Active profile")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Toggle(isOn: $model.blockAllTraffic) { Label("Block All", systemImage: model.blockAllTraffic ? "xmark.octagon.fill" : "xmark.octagon") }
                .toggleStyle(.button).tint(.red)
                .help(
                    model.blockAllTraffic
                        ? "Every connection is blocked. Click to let connections through again."
                        : "Block every connection until you turn this off. Loopback and OpenConnection keep working.")
        }
    }
}

/// The same controls in the menu bar, so every toolbar command has a menu item.
public struct ProtectionCommands: Commands {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some Commands {
        CommandMenu("Protection") {
            Toggle("Network Filter", isOn: $model.filterEnabled).keyboardShortcut("f", modifiers: [.command, .shift])
            Picker("Connections No Rule Covers", selection: $model.operationMode) {
                ForEach([OperationMode.interactive, .silentAllow, .silentDeny], id: \.self) { Text(verbatim: $0.shortTitle).tag($0) }
            }
            Divider()
            Toggle("Block All Traffic", isOn: $model.blockAllTraffic).keyboardShortcut("b", modifiers: [.command, .shift])
            Toggle("DNS Blocking", isOn: Bindable(model.store).settings.dns.dnsBlocking)
        }
    }
}

/// Red strip under the toolbar while Block All is on, so the state is never only a toggle's colour.
struct BlockAllBanner: View {
    @Bindable var model: AppModel
    var body: some View {
        if model.blockAllTraffic {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny)
                Text("Block All is on: every new connection is denied.").font(.callout.weight(.medium))
                Spacer()
                Button("Turn Off") { model.blockAllTraffic = false }.controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 7).background(Theme.deny.opacity(0.14))
        }
    }
}

// MARK: Rules with a scope bar

/// Rules with the categories as a scope bar instead of sidebar rows (sidebars show at most two levels).
struct RulesSection: View {
    @Bindable var model: AppModel
    @Binding var scope: RuleSidebarItem
    var newGroup: () -> Void
    private var store: RuleStore { model.store }
    private static let primary: [RuleSidebarItem] = [.all, .active, .denied, .temporary, .recentlyUsed, .unapproved]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Self.primary) { item in scopeButton(item) }
                Menu {
                    Button(RuleSidebarItem.recentChanges.title) { scope = .recentChanges }
                    Section("Rule Groups") {
                        ForEach(store.ruleGroups, id: \.id) { g in Button(store.groupName(g.id)) { scope = .group(g.id) } }
                        Button("New Rule Group…", action: newGroup).disabled(store.editingLocked)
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
            RulesContentView(model: model, item: scope, embedded: true).id(scope)
        }
    }
    private func scopeButton(_ item: RuleSidebarItem) -> some View {
        let on = scope == item
        return Button {
            scope = item
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: item.title)
                Text(verbatim: RuleQuery.count(in: store, item: item).formatted()).foregroundStyle(on ? .white.opacity(0.8) : .secondary)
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
    @Bindable var model: AppModel
    var open: (MainSelection) -> Void
    var addList: (_ name: String, _ url: String) -> Void
    @State private var problem: String?
    private var store: RuleStore { model.store }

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
                        if store.blocklists.isEmpty { emptyState }
                        ForEach(store.blocklists, id: \.id) { listRow($0) }
                    }
                    .frame(minWidth: 420, maxWidth: .infinity, alignment: .topLeading)
                    topBlocked.frame(width: 340)
                }
            }
            .padding(20)
        }
        .navigationTitle("Blocklists")
        .errorAlert($problem)
        .task { await model.dns.acquire() }
        .onDisappear { Task { await model.dns.release() } }
    }

    private var header: some View {
        let lists = store.blocklists
        let on = lists.filter(\.enabled).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Telemetry and tracker blocking").font(.title2.weight(.bold))
                    Text("Names on these lists never resolve on this Mac, for every program, like Pi-hole. Their connections are denied too.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle("DNS Blocking", isOn: Bindable(store).settings.dns.dnsBlocking).toggleStyle(.switch).labelsHidden()
                    .help(
                        store.settings.dns.dnsBlocking
                            ? "Blocked names get 0.0.0.0. Switch off to only deny their connections." : "Switch on so blocked names do not resolve at all.")
            }
            HStack(spacing: 22) {
                figure("\(model.monitor.daily.blocked)", tr("connections blocked today"), tint: Theme.deny)
                figure("\(model.dns.summary?.blockedCount ?? 0)", tr("names blocked in 2 minutes"))
                figure("\(on) / \(lists.count)", tr("lists on"))
            }
            if !model.activation.state(.dnsProxy).isActive { Banner(text: "The DNS proxy is not running, so names still resolve. Turn it on in Status.") }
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
            Button("Add Built-in Telemetry Lists") { act { try store.installMissingBuiltInBlocklists() } }.disabled(store.editingLocked)
        }
    }

    private var addMenu: some View {
        Menu {
            let missing = BuiltInBlocklists.catalogue.filter { store.builtInGroup($0.id) == nil }
            Section("Built-in Telemetry Lists") {
                ForEach(missing) { item in Button(tr(item.name)) { act { _ = try store.installBuiltIn(item) } } }
                if missing.isEmpty { Text("All built-in lists are added") }
            }
            Section("Public Lists from the Web (update automatically)") {
                ForEach(BuiltInBlocklists.suggestedSubscriptions) { s in Button(s.name) { addList(s.name, s.url) } }
            }
            Divider()
            Button("List from a Web Address…") { addList("", "") }
            Button("Manage Lists from the Web…") { open(.subscriptions) }
        } label: {
            Label("Add List", systemImage: "plus")
        }
        .fixedSize().disabled(store.editingLocked)
    }

    /// Name and description, entry count, where it applies (profiles that switch it off) and the switch.
    private func listRow(_ g: RuleGroup) -> some View {
        let meta = store.groupMetadata[g.id]
        let off = (g.disabledInProfiles ?? []).compactMap { id in store.profiles.first { $0.id == id }?.name }
        return HStack(spacing: 12) {
            Image(systemName: meta?.builtInID != nil ? "eye.slash" : "hand.raised").font(.title3).foregroundStyle(g.enabled ? Theme.deny : .secondary).frame(
                width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: store.groupName(g.id)).font(.body.weight(.semibold)).foregroundStyle(g.enabled ? .primary : .secondary).lineLimit(1)
                Text(verbatim: meta?.details.isEmpty == false ? meta!.details : (meta?.subscriptionURL ?? "")).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
                if let sub = store.subscription(forGroup: g.id) { onlineStatus(sub) }
            }
            Spacer(minLength: 8)
            Button {
                open(.rules(.blocklist(g.id)))
            } label: {
                Text("\(store.rules(inGroup: g.id).count) entries")
            }.buttonStyle(.link).font(.callout)
            Menu {
                ForEach(store.profiles, id: \.id) { p in
                    Toggle(
                        p.name,
                        isOn: Binding(
                            get: { store.group(g.id, appliesIn: p.id) }, set: { on in act { try store.setGroup(g.id, disabled: !on, inProfile: p.id) } }))
                }
                if store.profiles.isEmpty { Text("Create a profile to switch this list off in it") }
            } label: {
                Text(off.isEmpty ? tr("Everywhere") : String(format: tr("Off in %@"), off.joined(separator: ", ")))
            }
            .fixedSize().help("Profiles in which this list applies")
            Toggle("Active", isOn: Binding(get: { g.enabled }, set: { on in act { try store.setGroupEnabled(on, groupID: g.id) } }))
                .toggleStyle(.switch).labelsHidden().disabled(store.editingLocked)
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
            Button("Update Now") { Task { do { _ = try await store.updateSubscription(sub, force: false) } catch { problem = String(describing: error) } } }
                .buttonStyle(.link).font(.caption).disabled(store.editingLocked)
        }
    }

    private var topBlocked: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Most Blocked Names").font(.title3.weight(.semibold))
            let top = model.dns.topBlocked
            if top.isEmpty { Text("Nothing blocked in the DNS log read so far.").font(.callout).foregroundStyle(.secondary) }
            ForEach(top.prefix(12), id: \.name) { item in
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.deny).accessibilityHidden(true)
                    Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(item.count)×").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button("Allow") { allow(item.name) }.controlSize(.small).disabled(store.editingLocked)
                        .help("Adds a rule that allows this name for every program, so it resolves again")
                }
            }
        }
        .padding(14).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 12))
    }
    private func allow(_ name: String) {
        var r = Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, name))
        r.notes = tr("Allowed from the DNS dashboard.")
        act { _ = try store.add(r, approved: true) }
    }
    private func act(_ change: () throws -> Void) {
        do {
            try change()
            model.simulation.refresh()
        } catch { problem = String(describing: error) }
    }
}

// MARK: DNS (dashboard and log in one place)

struct DNSPage: View {
    @Bindable var model: AppModel
    @State private var tab = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) {
                Text("Dashboard").tag(0)
                Text("Log").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, 8)
            Divider()
            if tab == 0 { DNSDashboardView(model: model) } else { DNSLogView(model: model) }
        }
        .navigationTitle("DNS")
    }
}

// MARK: Profiles

struct ProfilesPage: View {
    @Bindable var model: AppModel
    var open: (MainSelection) -> Void
    var newProfile: () -> Void
    private var store: RuleStore { model.store }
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
                    }.disabled(store.editingLocked)
                }
                profileRow(nil)
                ForEach(store.profiles, id: \.id) { profileRow($0) }
                if store.profiles.isEmpty { Text("No profiles yet. Rules without a profile apply everywhere.").foregroundStyle(.secondary) }
            }.padding(20)
        }
        .navigationTitle("Profiles")
    }
    private func profileRow(_ p: Profile?) -> some View {
        let active = store.activeProfileID == p?.id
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
                Text("\(RuleQuery.count(in: store, item: .profile(p?.id))) rules")
            }.buttonStyle(.link)
            if let p {
                Toggle("Active", isOn: Binding(get: { active }, set: { on in model.activateProfile(on ? p.id : nil) })).toggleStyle(.switch).labelsHidden()
                    .disabled(!store.settings.security.allowProfileSwitching)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: Status (components, service, simulation, alerts queue)

struct StatusPage: View {
    @Bindable var model: AppModel
    @Binding var tab: StatusTab
    enum StatusTab: String, CaseIterable, Identifiable {
        case components, service, simulation, alerts
        var id: String { rawValue }
    }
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
            case .components: ActivationView(model: model)
            case .service: ServicePanel(model: model)
            case .simulation: SimulationView(model: model)
            case .alerts: AlertQueueView(model: model)
            }
        }
        .navigationTitle("Status")
    }
}
