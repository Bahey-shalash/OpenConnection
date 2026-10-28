import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

enum MainSelection: Hashable {
    case activity, destinations, alerts, rules(RuleSidebarItem), blocklists, dns, profiles, status, subscriptions
    // Older deep-link targets, shown inside the sections above.
    case overview, simulation, service, setup
}

/// One sidebar line: tinted symbol, title and an optional count.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let tint: Color
    var count: Int?
    var dimmed = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: title).lineLimit(1).truncationMode(.tail).foregroundStyle(dimmed ? .secondary : .primary)
            Spacer(minLength: 4)
            if let count { CountBadge(count: count) }
        }
    }
}

public struct MainWindowView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @State private var selection: MainSelection
    @State private var ruleScope: RuleSidebarItem = .all
    @State private var statusTab: StatusPage.StatusTab = .components
    @State private var sheet: Sheet?
    @State private var showTour = false
    enum Sheet: Identifiable, Hashable {
        case group, blocklist(name: String, url: String), profile
        var id: Self { self }
    }

    public init(model: AppModel, start: String? = nil) {
        self.model = model
        var scope: RuleSidebarItem = .all
        var tab: StatusPage.StatusTab = .components
        let initial: MainSelection
        switch start {
        case "alerts": initial = .alerts
        case "simulation":
            initial = .status
            tab = .simulation
        case "service":
            initial = .status
            tab = .service
        case "setup": initial = .status
        case "subscriptions": initial = .subscriptions
        case "destinations": initial = .destinations
        case "blocklists": initial = .blocklists
        case "dns": initial = .dns
        case "profiles": initial = .profiles
        case "maintenance":
            initial = .rules(.all)
            scope = .maintenance(.noIdentityCheck)
        case "unused":
            initial = .rules(.all)
            scope = .maintenance(.unused)
        case "suggestions":
            initial = .rules(.all)
            scope = .suggestion(.alertTimeout)
        case "denied":
            initial = .rules(.all)
            scope = .denied
        case "unapproved":
            initial = .rules(.all)
            scope = .unapproved
        case "temporary":
            initial = .rules(.all)
            scope = .temporary
        case "all", "rules": initial = .rules(.all)
        case "active":
            initial = .rules(.all)
            scope = .active
        default: initial = .activity
        }
        _selection = State(initialValue: initial)
        _ruleScope = State(initialValue: scope)
        _statusTab = State(initialValue: tab)
    }
    private var store: RuleStore { model.store }

    /// Moves to a section; a rule category becomes the Rules section's scope, older targets open inside their section.
    private func go(_ target: MainSelection) {
        switch target {
        case .rules(let item):
            ruleScope = item
            selection = .rules(.all)
        case .overview: selection = .activity
        case .simulation:
            statusTab = .simulation
            selection = .status
        case .service:
            statusTab = .service
            selection = .status
        case .setup:
            statusTab = .components
            selection = .status
        default: selection = target
        }
    }

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
        } detail: {
            VStack(spacing: 0) {
                BlockAllBanner(model: model)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar { GlobalControls(model: model) }
        .sheet(item: $sheet) { s in
            switch s {
            case .group: NewGroupSheet(model: model) { go(.rules(.group($0.id))) }
            case .blocklist(let name, let url): NewBlocklistSheet(model: model, name: name, url: url) { go(.rules(.blocklist($0.id))) }
            case .profile: NewProfileSheet(model: model) { go(.rules(.profile($0.id))) }
            }
        }
        .frame(minWidth: 1000, minHeight: 640)
        .sheet(isPresented: $showTour) { WelcomeTourView(model: model) }
        .onChange(of: model.navigation) { _, request in
            if let request { consume(request) }
        }
        .onOpenURL { model.handle($0) }
        .onAppear {
            // A window opened by the request itself (closed before) never sees `onChange` for the value that was already set.
            if let pending = model.navigation { consume(pending) }
            model.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) })
            model.settingsOpener = { openSettings() }
            if !store.settings.general.welcomeShown && ProcessInfo.processInfo.environment["OPENCONNECTION_NO_TOUR"] == nil { showTour = true }
            // Used by verification runs to open the secondary windows without clicking the menu bar.
            for id in (ProcessInfo.processInfo.environment["OPENCONNECTION_OPEN_WINDOWS"] ?? "").split(separator: ",") {
                if id == "settings" { openSettings() } else { openWindow(id: String(id)) }
            }
        }
    }

    /// Goes where a link, alert or menu asked, then clears the request so it is not applied twice.
    private func consume(_ request: NavigationRequest) {
        switch request.target {
        case .rules(let item): go(.rules(item))
        case .profile(let id): go(.rules(.profile(id)))
        case .groupDigest(let digest):
            if let g = store.groups.first(where: { store.groupName($0.id) == digest || $0.id == digest }) {
                go(.rules(g.isBlocklist ? .blocklist(g.id) : .group(g.id)))
            }
        case .subscribe(let url):
            selection = .subscriptions
            model.pendingSubscriptionURL = url
        case .welcome: showTour = true
        case .alerts: selection = .alerts
        case .overview: selection = .activity
        case .destinations: selection = .destinations
        case .blocklists: selection = .blocklists
        }
        model.navigation = nil
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .activity, .overview: MonitorWindowView(model: model, embedded: true)
        case .destinations: DestinationsView(model: model)
        case .alerts: AlertQueueView(model: model)
        case .rules: RulesSection(model: model, scope: $ruleScope, newGroup: { sheet = .group })
        case .blocklists: BlocklistsPage(model: model, open: go, addList: { sheet = .blocklist(name: $0, url: $1) })
        case .subscriptions: SubscriptionsView(model: model)
        case .dns: DNSPage(model: model)
        case .profiles: ProfilesPage(model: model, open: go, newProfile: { sheet = .profile })
        case .status, .simulation, .service, .setup: StatusPage(model: model, tab: $statusTab)
        }
    }

    // MARK: sidebar (two levels at most)

    /// The row a selection highlights: Subscriptions sits under Blocklists, the older targets under their sections.
    private var sidebarSelection: Binding<MainSelection?> {
        Binding(
            get: {
                switch selection {
                case .rules: .rules(.all)
                case .subscriptions: .blocklists
                case .overview: .activity
                case .simulation, .service, .setup: .status
                default: selection
                }
            },
            set: { new in
                guard let new else { return }
                if case .rules = new, case .rules = selection { return }
                go(new == .rules(.all) ? .rules(ruleScope) : new)
            })
    }

    private var sidebar: some View {
        let lists = store.blocklists
        let running = model.activation.canRunFilter
        return List(selection: sidebarSelection) {
            Section("Monitor") {
                SidebarRow(title: tr("Activity"), symbol: "waveform.path.ecg", tint: .accentColor).tag(MainSelection.activity)
                    .help("What programs are connecting to now, on a map")
                SidebarRow(
                    title: tr("Destinations"), symbol: "network", tint: .cyan,
                    count: model.destinations.records.isEmpty ? nil : model.destinations.records.count
                ).tag(MainSelection.destinations)
                    .help("Every server each program has connected to")
                if !model.alerts.pending.isEmpty {
                    SidebarRow(title: tr("Connection Alerts"), symbol: "bell.badge", tint: .orange, count: model.alerts.pending.count).tag(MainSelection.alerts)
                }
            }
            Section("Protection") {
                SidebarRow(title: tr("Rules"), symbol: "checklist", tint: .accentColor, count: RuleQuery.count(in: store, item: .all)).tag(
                    MainSelection.rules(.all)
                )
                .help("Allow and deny rules for programs and servers")
                SidebarRow(title: tr("Blocklists"), symbol: "hand.raised", tint: .red, count: lists.isEmpty ? nil : lists.filter(\.enabled).count).tag(
                    MainSelection.blocklists
                )
                .help("Telemetry and tracker lists, and DNS blocking")
                SidebarRow(title: tr("DNS"), symbol: "network.badge.shield.half.filled", tint: .teal).tag(MainSelection.dns)
                    .help("Encrypted DNS, the DNS log and what was blocked")
            }
            Section("Setup") {
                SidebarRow(title: tr("Profiles"), symbol: "person.crop.square", tint: .indigo, count: store.profiles.isEmpty ? nil : store.profiles.count).tag(
                    MainSelection.profiles)
                SidebarRow(title: tr("Status"), symbol: running ? "checkmark.seal.fill" : "exclamationmark.triangle.fill", tint: running ? .green : .orange)
                    .tag(MainSelection.status)
                    .help(running ? "The filter, DNS proxy and policy service are running" : "Some components are not running")
            }
        }
        .listStyle(.sidebar)
    }
}
