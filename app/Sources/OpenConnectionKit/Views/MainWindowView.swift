import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

public struct MainWindowView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(MonitorActions.self) private var actions
    @Environment(AppsScreenModel.self) private var apps
    @Environment(QuickControls.self) private var controls
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    @State private var location: MainLocation
    @State private var sheet: Sheet?
    @State private var explainsPage = false
    @State private var clicks = SidebarClicks()
    enum Sheet: Identifiable, Hashable {
        case group, blocklist(name: String, url: String), profile
        var id: Self { self }
    }

    public init(start: MainDestination = .home) { self.init(location: MainLocation(start: start)) }
    init(location: MainLocation) { _location = State(initialValue: location) }

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: WindowLayout.sidebar.lowerBound, ideal: 220, max: WindowLayout.sidebar.upperBound)
        } detail: {
            VStack(spacing: 0) {
                LinkBanner()
                // Home says both in its first sentence.
                if location.section != .home {
                    ProtectionBanner(isAtParts: location.showsParts) { go(.status(.components)) }
                    BlockAllBanner()
                }
                // One pane, so nothing to split. Without it macOS (27.3) drops the keyboard focus that code gives to anything on a page that was
                // not there when the window opened: a click picked a row for a blink, and the arrow keys and "the new row is picked" did nothing.
                // Each page gets its own pane, because a pane hands on only the first title it was given.
                VSplitView { detail.frame(maxWidth: .infinity, maxHeight: .infinity) }.id(location.section).changeStrip()
            }
            // The window is as low as it says below. Without this a page's own least height counts: a notice that wraps to one word a line at the
            // narrowest width made the Rules page higher than the window, which then slid the sidebar and the page's top out of sight.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            // Counts for every list, table and page in here.
            .alive()
            .givesRoomToSidebar()
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { BackAndForward(trail: navigator.trail, go: go) }
            GlobalControls(page: location.section, explainsPage: $explainsPage)
        }
        .focusedSceneValue(\.explainsPage, $explainsPage)
        .sheet(item: $sheet, content: making)
        .frame(minWidth: WindowLayout.main, minHeight: WindowLayout.mainHeight)
        .sheet(isPresented: $location.showTour) { WelcomeTourView() }
        .modifier(DamagedStateQuestion()).modifier(SetupContinues())
        .onChange(of: navigator.pending) { _, _ in navigator.deliverPending(to: &location) }
        .onChange(of: location, initial: true) { _, now in
            navigator.leftAt = now
            navigator.leftAt?.showTour = false
        }
        .onAppear {
            // A window opened by the request itself (closed before) never sees `onChange` for the value that was already set.
            navigator.deliverPending(to: &location)
            navigator.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) })
            navigator.settingsOpener = { openSettings() }
            if !settingsStore.settings.general.welcomeShown && DevelopmentSwitches.current["OPENCONNECTION_NO_TOUR"] == nil { location.showTour = true }
            // Used by verification runs to open the secondary windows without clicking the menu bar.
            for id in (DevelopmentSwitches.current["OPENCONNECTION_OPEN_WINDOWS"] ?? "").split(separator: ",") {
                if id == "settings" { openSettings() } else { openWindow(id: String(id)) }
            }
        }
    }

    @ViewBuilder private func making(_ sheet: Sheet) -> some View {
        switch sheet {
        case .group: NewGroupSheet { go(.rules(.group($0.id))) }
        // The page they were made from shows the new one.
        case .blocklist(let name, let url): NewBlocklistSheet(name: name, url: url) { _ in }
        case .profile: NewProfileSheet { _ in }
        }
    }
    private func go(_ destination: MainDestination) { navigator.trail.go(destination, in: &location) }
    /// The tabs of a page. Another one is a step that Back takes back.
    private func visiting<Tab>(_ tab: Tab, by destination: @escaping (Tab) -> MainDestination) -> Binding<Tab> {
        Binding(get: { tab }, set: { go(destination($0)) })
    }

    @ViewBuilder private var detail: some View {
        switch location.section {
        case .home: HomeView(open: { go($0) })
        case .activity: MonitorWindowView(embedded: true)
        case .apps: AppsView(selection: $location.selectedApp, open: { go($0) })
        case .destinations: DestinationsView()
        case .alerts: AlertQueueView()
        case .rules:
            RulesSection(
                scope: visiting(location.ruleScope) { .rules($0) }, searchRequest: $location.ruleSearch, newGroup: { sheet = .group },
                leave: { location.ruleScope = .all })
        case .blocklists: BlockingView(open: { go($0) }, addList: { sheet = .blocklist(name: $0, url: $1) })
        case .subscriptions: SubscriptionsView()
        case .dns: DNSPage()
        case .profiles: ProfilesPage(open: { go($0) }, newProfile: { sheet = .profile })
        case .status: StatusPage(tab: visiting(location.statusTab) { .status($0) })
        }
    }

    // MARK: sidebar (two levels at most)

    /// The highlighted row. A click goes to its section.
    private var sidebarSelection: Binding<MainSection?> {
        Binding(
            get: { location.sidebarRow },
            set: { new in
                guard let new else { return }
                clicks.chose(new, withKeys: NSApp.currentEvent?.type == .keyDown)
                go(.page(new))
            })
    }

    /// A click on the row that is chosen already leads from a page under it, or from what a link picked there, back to its first page.
    private func choose(_ row: MainSection) {
        if clicks.ended(on: row, current: location.sidebarRow) { go(.top(of: row)) }
    }

    private var partsRun: Bool { activation.allRun(protection: controls.protection) }
    /// Five places for every day, and below them the four for people who want to see how it works.
    private var sidebar: some View {
        List(selection: sidebarSelection) {
            // Not in a group of their own: one without a title gets an empty row above it, which VoiceOver counts.
            Label("Home", systemImage: "house").again(.home, choose).tag(MainSection.home)
            // The row stays while its page is open, also after the last answer.
            if !alerts.queue.pending.isEmpty || location.section == .alerts {
                Label("Questions", systemImage: "questionmark.bubble").badge(alerts.queue.pending.count).again(.alerts, choose).tag(MainSection.alerts)
                    .help("Apps that wait for your answer")
            }
            Label("Map", systemImage: "globe.europe.africa").again(.activity, choose).tag(MainSection.activity).help("Where apps connect right now")
            Label("Apps", systemImage: "square.grid.2x2").again(.apps, choose).tag(MainSection.apps).help("What each app may do, and where it goes")
                .opensUnderDrag(for: [.app], open: { go(.page(.apps)) }, takes: [.app]) { items in
                    if let app = items.compactMap(\.app).first { go(apps.page(forDropped: app)) }
                }
            Label("Blocking", systemImage: "hand.raised").again(.blocklists, choose).tag(MainSection.blocklists).help(
                "Lists and sites that are blocked for every app"
            )
            .opensUnderDrag(
                for: [.file], open: { go(.blocklists) }, takes: [.site], isOff: settingsStore.editingLocked,
                address: .list { sheet = .blocklist(name: "", url: $0) }
            ) { items in
                actions.blockForEveryApp(items.flatMap(\.sites))
            }
            Label("Profiles", systemImage: "person.crop.square").again(.profiles, choose).tag(MainSection.profiles).help(
                "Different rules for home, work and travel"
            )
            .opensUnderDrag(for: [.rules], open: { go(.profiles) })
            Section("Advanced") {
                Label("Rules", systemImage: "checklist").again(.rules, choose).tag(MainSection.rules).help("Every rule, one by one")
                    .opensUnderDrag(for: Set(Carried.Kind.allCases), open: { go(.page(.rules)) })
                Label("History", systemImage: "clock.arrow.circlepath").again(.destinations, choose).tag(MainSection.destinations).help(
                    "Every site each app has connected to")
                Label("DNS", systemImage: "character.book.closed").again(.dns, choose).tag(MainSection.dns).help("How names are looked up, and through whom")
                Label("System", systemImage: partsRun ? "gearshape.2" : "exclamationmark.triangle").again(.status, choose).tag(
                    MainSection.status
                )
                .help("What OpenConnection installed on this Mac, and whether it runs")
                .accessibilityLabel(Text(verbatim: partsRun ? tr("System") : tr("System") + ", " + tr("Warning")))
            }
        }
        // A sidebar draws its sections as folds. Our own fold would give them arrows and another inset.
        .listStyle(.sidebar).disclosureGroupStyle(.automatic).motion(.standard, value: alerts.queue.pending.isEmpty)
    }
}

/// The two arrows of every window that shows one page after another.
private struct BackAndForward: View {
    let trail: PageTrail
    let go: (MainDestination) -> Void
    var body: some View {
        ControlGroup {
            Button {
                go(.back)
            } label: {
                Label("Back", systemImage: "chevron.backward")
            }.disabled(trail.back.isEmpty).help("Back (⌘[)")
            Button {
                go(.forward)
            } label: {
                Label("Forward", systemImage: "chevron.forward")
            }.disabled(trail.ahead.isEmpty).help("Forward (⌘])")
        }.controlGroupStyle(.navigation)
    }
}

extension View {
    /// Hears of a click on a sidebar row also when the row is chosen already, which the list itself says nothing about.
    fileprivate func again(_ row: MainSection, _ choose: @escaping (MainSection) -> Void) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { choose(row) })
    }
}

/// On whatever page the person left for System Settings to allow the parts, the setup goes on when they come back.
private struct SetupContinues: ViewModifier {
    @Environment(ActivationModel.self) private var activation
    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !activation.isSetUp { Task { await activation.refreshFromSystem() } }
        }
    }
}

/// The question `DamagedStatePrompt` asks once.
private struct DamagedStateQuestion: ViewModifier {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var isAsking = false
    func body(content: Content) -> some View {
        content
            .alert("A file OpenConnection needs at startup was damaged", isPresented: $isAsking) {
                Button("Let Them Pass") { settingsStore.settings.general.filterDamagedStateDefault = .allow }
                Button("Block Them") { settingsStore.settings.general.filterDamagedStateDefault = .block }
            } message: {
                Text(
                    """
                    It is repaired, and nothing else was lost. Connections passed for a moment, until protection was running. If it happens \
                    again, should they pass or be blocked for that moment?
                    """
                )
            }
            .onChange(of: DamagedStatePrompt.isPending(settings: settingsStore.settings, filter: mirror.status.filterVerification), initial: true) {
                _, pending in
                if pending { isAsking = true }
            }
    }
}
