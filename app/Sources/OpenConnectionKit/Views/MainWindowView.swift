import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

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
    @Environment(Navigator.self) private var navigator
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(ActivationModel.self) private var activation
    @Environment(DestinationLog.self) private var destinations
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @State private var location: MainLocation
    @State private var sheet: Sheet?
    enum Sheet: Identifiable, Hashable {
        case group, blocklist(name: String, url: String), profile
        var id: Self { self }
    }

    public init(start: MainDestination = .activity) { _location = State(initialValue: MainLocation(start: start)) }

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: WindowLayout.sidebar.lowerBound, ideal: 220, max: WindowLayout.sidebar.upperBound)
        } detail: {
            VStack(spacing: 0) {
                ProtectionBanner { location.go(.status(.components)) }
                BlockAllBanner()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar { GlobalControls() }
        .sheet(item: $sheet) { s in
            switch s {
            case .group: NewGroupSheet { location.go(.rules(.group($0.id))) }
            case .blocklist(let name, let url): NewBlocklistSheet(name: name, url: url) { location.go(.rules(.blocklist($0.id))) }
            case .profile: NewProfileSheet { location.go(.rules(.profile($0.id))) }
            }
        }
        .frame(minWidth: WindowLayout.main, minHeight: 640)
        .sheet(isPresented: $location.showTour) { WelcomeTourView() }
        .onChange(of: navigator.pending) { _, _ in navigator.deliverPending(to: &location) }
        .onOpenURL { navigator.handle($0) }
        .onAppear {
            // A window opened by the request itself (closed before) never sees `onChange` for the value that was already set.
            navigator.deliverPending(to: &location)
            navigator.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) })
            navigator.settingsOpener = { openSettings() }
            if !settingsStore.settings.general.welcomeShown && ProcessInfo.processInfo.environment["OPENCONNECTION_NO_TOUR"] == nil { location.showTour = true }
            // Used by verification runs to open the secondary windows without clicking the menu bar.
            for id in (ProcessInfo.processInfo.environment["OPENCONNECTION_OPEN_WINDOWS"] ?? "").split(separator: ",") {
                if id == "settings" { openSettings() } else { openWindow(id: String(id)) }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch location.section {
        case .activity: MonitorWindowView(embedded: true)
        case .destinations: DestinationsView()
        case .alerts: AlertQueueView()
        case .rules: RulesSection(scope: $location.ruleScope, searchRequest: $location.ruleSearch, newGroup: { sheet = .group })
        case .blocklists: BlocklistsPage(open: { location.go($0) }, addList: { sheet = .blocklist(name: $0, url: $1) })
        case .subscriptions: SubscriptionsView()
        case .dns: DNSPage()
        case .profiles: ProfilesPage(open: { location.go($0) }, newProfile: { sheet = .profile })
        case .status: StatusPage(tab: $location.statusTab)
        }
    }

    // MARK: sidebar (two levels at most)

    /// The highlighted row. A click goes to its section.
    private var sidebarSelection: Binding<MainSection?> {
        Binding(
            get: { location.sidebarRow },
            set: { new in
                guard let new else { return }
                location.selectRow(new)
            })
    }

    private var sidebar: some View {
        let lists = repository.blocklists
        let running = activation.canRunFilter
        return List(selection: sidebarSelection) {
            Section("Monitor") {
                SidebarRow(title: tr("Activity"), symbol: "waveform.path.ecg", tint: .accentColor).tag(MainSection.activity)
                    .help("What programs are connecting to now, on a map")
                SidebarRow(
                    title: tr("Destinations"), symbol: "network", tint: .cyan,
                    count: destinations.records.isEmpty ? nil : destinations.records.count
                ).tag(MainSection.destinations)
                    .help("Every server each program has connected to")
                if !alerts.queue.pending.isEmpty {
                    SidebarRow(title: tr("Connection Alerts"), symbol: "bell.badge", tint: .orange, count: alerts.queue.pending.count).tag(MainSection.alerts)
                }
            }
            Section("Protection") {
                SidebarRow(title: tr("Rules"), symbol: "checklist", tint: .accentColor, count: RuleQuery.count(in: repository, item: .all)).tag(
                    MainSection.rules
                )
                .help("Allow and deny rules for programs and servers")
                SidebarRow(
                    title: tr("Blocklists"), symbol: "hand.raised", tint: Theme.Kind.blocklist.tint, count: lists.isEmpty ? nil : lists.filter(\.enabled).count
                ).tag(
                    MainSection.blocklists
                )
                .help("Telemetry and tracker lists, and DNS blocking")
                SidebarRow(title: tr("DNS"), symbol: "network.badge.shield.half.filled", tint: .teal).tag(MainSection.dns)
                    .help("Encrypted DNS, the DNS log and what was blocked")
            }
            Section("Setup") {
                SidebarRow(
                    title: tr("Profiles"), symbol: "person.crop.square", tint: Theme.Kind.profile.tint,
                    count: repository.profiles.isEmpty ? nil : repository.profiles.count
                ).tag(
                    MainSection.profiles)
                SidebarRow(title: tr("Status"), symbol: running ? "checkmark.seal.fill" : "exclamationmark.triangle.fill", tint: running ? .green : .orange)
                    .tag(MainSection.status)
                    .help(running ? "The filter, DNS proxy and policy service are running" : "Some components are not running")
            }
        }
        .listStyle(.sidebar)
    }
}
