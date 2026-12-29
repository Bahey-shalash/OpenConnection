import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

public struct MainWindowView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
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

    public init(start: MainDestination = .home) { _location = State(initialValue: MainLocation(start: start)) }

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: WindowLayout.sidebar.lowerBound, ideal: 220, max: WindowLayout.sidebar.upperBound)
        } detail: {
            VStack(spacing: 0) {
                LinkBanner()
                // Home says both in its first sentence.
                if location.section != .home {
                    ProtectionBanner { location.go(.status(.components)) }
                    BlockAllBanner()
                }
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
        case .home: HomeView(open: { location.go($0) })
        case .activity: MonitorWindowView(embedded: true)
        case .apps: AppsView(selection: $location.selectedApp, open: { location.go($0) })
        case .destinations: DestinationsView()
        case .alerts: AlertQueueView()
        case .rules: RulesSection(scope: $location.ruleScope, searchRequest: $location.ruleSearch, newGroup: { sheet = .group })
        case .blocklists: BlockingView(open: { location.go($0) }, addList: { sheet = .blocklist(name: $0, url: $1) })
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

    /// Five places for every day, and below them the four for people who want to see how it works.
    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section {
                Label("Home", systemImage: "house").tag(MainSection.home)
                if !alerts.queue.pending.isEmpty {
                    Label("Questions", systemImage: "questionmark.bubble").badge(alerts.queue.pending.count).tag(MainSection.alerts)
                        .help("Apps that wait for your answer")
                }
                Label("Map", systemImage: "globe.europe.africa").tag(MainSection.activity).help("Where apps connect right now")
                Label("Apps", systemImage: "square.grid.2x2").tag(MainSection.apps).help("What each app may do, and where it goes")
                Label("Blocking", systemImage: "hand.raised").tag(MainSection.blocklists).help("Lists and sites that are blocked for every app")
                Label("Profiles", systemImage: "person.crop.square").tag(MainSection.profiles).help("Different rules for home, work and travel")
            }
            Section("Advanced") {
                Label("Rules", systemImage: "checklist").tag(MainSection.rules).help("Every rule, one by one")
                Label("History", systemImage: "clock.arrow.circlepath").tag(MainSection.destinations).help("Every place each app has connected to")
                Label("DNS", systemImage: "character.book.closed").tag(MainSection.dns).help("How names are looked up, and through whom")
                Label("System", systemImage: activation.canRunFilter ? "gearshape.2" : "exclamationmark.triangle").tag(MainSection.status)
                    .help("What OpenConnection installed on this Mac, and whether it runs")
            }
        }
        .listStyle(.sidebar).motion(.standard, value: alerts.queue.pending.isEmpty)
    }
}
