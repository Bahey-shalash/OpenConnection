import SwiftUI
import PolicyCore
import PolicyWire

// The smaller pages of the main window (design/DESIGN.md): Rules, DNS, Profiles and System.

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
                if scope == .proposed || !repository.proposals.isEmpty { scopeButton(.proposed).transition(.card) }
                Menu {
                    Button(RuleSidebarItem.recentChanges.title) { scope = .recentChanges }
                    Section("Rule Groups") {
                        ForEach(repository.ruleGroups, id: \.id) { g in Button(repository.groupName(g.id)) { scope = .group(g.id) } }
                        Button("New Rule Group…", action: newGroup).disabled(settingsStore.editingLocked)
                    }
                    Section("Review") {
                        ForEach(MaintenanceKind.allCases) { k in Button(RuleSidebarItem.maintenance(k).title) { scope = .maintenance(k) } }
                    }
                    Section("Suggestions from Questions") {
                        ForEach(SuggestionKind.allCases) { k in Button(RuleSidebarItem.suggestion(k).title) { scope = .suggestion(k) } }
                    }
                } label: {
                    Text(Self.primary.contains(scope) || scope == .proposed ? tr("More") : scope.title)
                }
                .menuStyle(.button).fixedSize().help("Rule groups, recent changes and rules to review")
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt8)
            Divider()
            if scope == .proposed {
                SuggestedRulesView()
            } else {
                RulesContentView(item: scope, embedded: true, searchRequest: $searchRequest).id(scope)
            }
        }
        .motion(.standard, value: repository.proposals.isEmpty)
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
            .font(.callout.weight(on ? .semibold : .regular)).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt4)
            .foregroundStyle(on ? .white : .primary)
            .background(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Theme.panelBackground), in: Capsule())
        }
        .buttonStyle(.plain).help(Text(verbatim: item.explanation)).accessibilityAddTraits(on ? .isSelected : [])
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
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, Theme.Spacing.pt8)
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
    @Environment(Navigator.self) private var navigator
    var open: (MainDestination) -> Void
    var newProfile: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("A profile adds its own rules while it is on, for example at work or on the road. It can also switch single lists off.")
                        .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("New Profile…", action: newProfile).disabled(settingsStore.editingLocked)
                }
                PageCard("Profiles") {
                    profileRow(nil)
                    ForEach(repository.profiles, id: \.id) { profileRow($0) }
                }
                PageCard("Switch with the Network") {
                    HStack {
                        Text(
                            verbatim: settingsStore.settings.profiles.automaticSwitching
                                ? tr("The profile changes by itself when this Mac joins a network you linked to it.") : tr("You change the profile yourself."))
                        Spacer(minLength: 8)
                        Button("Change…") { navigator.showSettings(.profiles) }
                    }
                }
            }
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .navigationTitle("Profiles")
    }
    private func profileRow(_ p: Profile?) -> some View {
        let active = repository.activeProfileID == p?.id
        return HStack(spacing: 12) {
            Image(systemName: p == nil ? "square.stack" : (active ? "person.crop.square.fill" : "person.crop.square")).font(.title3)
                .foregroundStyle(active && p != nil ? Color.accentColor : .secondary).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: p?.name ?? tr("Always")).fontWeight(.medium)
                Text(
                    verbatim: p.map { tr("New apps: %@", $0.mode.shortTitle) } ?? tr("Rules that apply whatever profile is on")
                ).font(.callout).foregroundStyle(.secondary)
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
    }
}

// MARK: System (parts, service, test)

struct StatusPage: View {
    @Binding var tab: StatusTab
    var body: some View {
        VStack(spacing: 0) {
            Picker("View", selection: $tab) {
                Text("Parts").tag(StatusTab.components)
                Text("Connection to the Service").tag(StatusTab.service)
                Text("Try Your Rules").tag(StatusTab.simulation)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, Theme.Spacing.pt8)
            Divider()
            switch tab {
            case .components: ActivationView()
            case .service: ServicePanel()
            case .simulation: SimulationView()
            }
        }
        .navigationTitle("System")
    }
}
