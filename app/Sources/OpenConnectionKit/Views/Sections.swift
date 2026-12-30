import SwiftUI
import PolicyCore
import PolicyWire

// The smaller pages of the main window (design/DESIGN.md): Rules, DNS and System.

// MARK: Rules with a scope bar

/// Rules with the categories as a scope bar instead of sidebar rows (sidebars show at most two levels).
struct RulesSection: View {
    @Environment(RulesScreenModel.self) private var rulesScreen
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
                        ForEach(repository.shownRuleGroups, id: \.id) { g in Button(repository.groupName(g.id)) { scope = .group(g.id) } }
                        Button("New Rule Group…", action: newGroup).disabled(settingsStore.editingLocked)
                    }
                    Section("Review") {
                        ForEach(MaintenanceKind.allCases) { k in Button(RuleSidebarItem.maintenance(k).title) { scope = .maintenance(k) } }
                    }
                    Section("Suggestions from Questions") {
                        ForEach(SuggestionKind.allCases) { k in Button(RuleSidebarItem.suggestion(k).title) { scope = .suggestion(k) } }
                    }
                } label: {
                    Text(verbatim: Self.primary.contains(scope) || scope == .proposed ? tr("More") : rulesScreen.title(scope))
                }
                .menuStyle(.button).fixedSize().help("Rule groups, recent changes and rules to review")
                .accessibilityAddTraits(Self.primary.contains(scope) || scope == .proposed ? [] : .isSelected)
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt8)
            Divider()
            if scope == .proposed {
                SuggestedRulesView()
            } else {
                RulesContentView(item: scope, searchRequest: $searchRequest, showScope: { scope = $0 }).id(scope)
            }
        }
        .motion(.standard, value: repository.proposals.isEmpty)
        .onChange(of: gone, initial: true) { if gone { scope = .all } }
    }
    /// The group, list or profile on screen was deleted.
    private var gone: Bool {
        switch scope {
        case .group(let id), .blocklist(let id): !repository.groups.contains { $0.id == id }
        case .profile(let id?): !repository.profiles.contains { $0.id == id }
        default: false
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
                    .contentTransition(.numericText()).motion(.quick, value: RuleQuery.count(in: repository, item: item))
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
    @Environment(DNSDashboardModel.self) private var dns
    var body: some View {
        @Bindable var dns = dns
        VStack(spacing: 0) {
            Picker("View", selection: $dns.tab) {
                Text("Dashboard").tag(0)
                Text("Log").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.vertical, Theme.Spacing.pt8)
            Divider()
            if dns.tab == 0 { DNSDashboardView() } else { DNSLogView() }
        }
        .navigationTitle("DNS")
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
