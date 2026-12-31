import Foundation
import Observation

/// Where the app is asked to go: links, shortcuts and views come in here, and the windows read the result. A request for the main window
/// stays here until that window takes it, so it also works when the window is closed and gets created by the request (BUG-ACT-04).
@MainActor @Observable public final class Navigator {
    /// Where the main window should go next. The window takes it with `deliverPending(to:)`.
    public private(set) var pending: MainDestination?
    public var settingsPane: SettingsPane = .general
    /// Where the main window was last. It starts there when its content is built again. Not observed: only a window that is built reads it.
    @ObservationIgnored var leftAt: MainLocation?
    /// Asked for from the menu: the Rules page takes it, opens the sheet and clears it.
    var wantsNewRule = false
    /// The way back.
    let trail = PageTrail()
    /// Closes the menu bar panel. Set while the panel shows.
    @ObservationIgnored var panelCloser: (() -> Void)?
    /// Opens the panel under the menu bar item, or closes it. False without the item: then the panel opens as a window.
    @ObservationIgnored var panelOpener: () -> Bool = { false }
    /// Brings the app in front of the others.
    @ObservationIgnored var activator: () -> Void = {}
    /// Told that a window is about to open.
    @ObservationIgnored var onOpen: () -> Void = {}
    /// Asks the host to open a window by id. Set when the scenes hand over their window actions.
    public var windowOpener: ((String) -> Void)?
    /// Asks the host to open the settings window. Set with `windowOpener`: the app runs for days without a window that could set it.
    public var settingsOpener: (() -> Void)?
    /// Windows asked for before the scenes handed over their window actions, at launch.
    private var waitingWindows: [AppWindow] = []
    /// Told when the scenes hand over their window actions.
    @ObservationIgnored var onWindowsAttached: ((_ open: @escaping (String) -> Void, _ dismiss: @escaping (String) -> Void) -> Void)?
    /// Why the last link was not followed, or not all the way. The main window shows it until it is dismissed or the next link comes.
    public private(set) var linkMessage: String?
    /// An address from a subscribe link, offered to the Subscriptions page.
    public var pendingSubscriptionURL: URL?
    private let monitor: MonitorScreenModel
    private let repository: RuleRepository

    public init(monitor: MonitorScreenModel, repository: RuleRepository) {
        self.monitor = monitor
        self.repository = repository
    }

    /// Gives the app the host's window actions, used by links, shortcuts and the alert window. The scenes call it at launch; a window may
    /// call it again, which only replaces the actions.
    public func attachWindows(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        windowOpener = open
        onWindowsAttached?(open, dismiss)
        let waiting = waitingWindows
        waitingWindows = []
        for window in waiting { open(window.id) }
    }

    /// Opens a window, or remembers it until the scenes are there to open it.
    public func open(_ window: AppWindow) {
        if window == .controlCenter, panelOpener() { return }
        guard let windowOpener else {
            if !waitingWindows.contains(window) { waitingWindows.append(window) }
            return
        }
        onOpen()
        if window == .controlCenter { windowOpener(window.id) } else { inPlaceOfThePanel { windowOpener(window.id) } }
    }

    /// Closes the menu bar panel, which would stay in front of the window, and opens the window a turn later. macOS puts the app that was in
    /// front before the panel back there as the panel closes. A window opened before that would stay behind that app.
    private func inPlaceOfThePanel(_ open: @escaping () -> Void) {
        guard let panelCloser else { return open() }
        self.panelCloser = nil
        panelCloser()
        Task {
            activator()
            open()
        }
    }

    public func dismissLinkMessage() { linkMessage = nil }
    private func refuseLink(_ message: String) {
        linkMessage = message
        open(.main)
    }

    /// Asks the main window to go somewhere and opens it.
    public func open(_ destination: MainDestination) {
        pending = destination
        open(.main)
    }

    /// Goes to a page that a link narrows first: a filter, a search, a selection. What the person had set there is put back when they go on.
    public func open(_ destination: MainDestination, narrowing: @escaping @MainActor () -> Void) {
        trail.narrow(narrowing)
        open(destination)
    }

    /// Opens Rules with the sheet for a new one.
    func makeRule() {
        wantsNewRule = true
        // The page of the suggested rules has no such sheet, which would then come up later, on the next list.
        open(leftAt?.ruleScope == .proposed ? .rules(.all) : .page(.rules))
    }

    /// The person wants to answer: the question comes to the front out of its badge, and takes their keys.
    func answerNow(_ alerts: AlertCoordinator) {
        alerts.bringUp()
        open(.alert)
        activator()
    }

    /// Opens Rules searched for a program or server name.
    public func showRules(for name: String) { open(.rules(.all, search: name)) }

    /// Opens what Home or the panel says is waiting.
    func open(_ need: HomeNeed) {
        if let pane = need.pane { showSettings(pane) } else if let page = need.destination { open(page) }
    }
    /// Opens the settings window on a pane.
    public func showSettings(_ pane: SettingsPane) {
        settingsPane = pane
        openSettings()
    }
    /// Opens the settings window on the pane it showed last.
    public func openSettings() {
        onOpen()
        inPlaceOfThePanel { [settingsOpener] in settingsOpener?() }
    }

    /// The main window takes the request and clears it, so it is not applied twice.
    public func deliverPending(to location: inout MainLocation) {
        guard let destination = pending else { return }
        pending = nil
        switch destination {
        case .groupNamed(let name):
            if let group = repository.groups.first(where: { [repository.groupName($0.id), repository.groupMetadata[$0.id]?.name, $0.id].contains(name) }) {
                trail.go(.rules(group.isBlocklist ? .blocklist(group.id) : .group(group.id)), in: &location)
            } else {
                linkMessage = tr("No rule group named “%@”.", name)
            }
        case .subscriptions(let offering):
            if let offering { pendingSubscriptionURL = offering }
            trail.go(destination, in: &location)
        default: trail.go(destination, in: &location)
        }
    }

    /// Opens what a link asks for. Returns the action, or nil when the link is not ours.
    @discardableResult public func handle(_ url: URL) -> DeepLinkAction? {
        guard let action = DeepLink.parse(url) else { return nil }
        linkMessage = nil
        switch action {
        case .monitor(let focus):
            // The link names what it shows. An old search would hide some of it, or all.
            if focus != .stalled { monitor.reset() }
            switch focus {
            case .chart:
                monitor.range = .fiveMinutes
                monitor.filter = .all
            case .totalTraffic24h, .sentTraffic24h, .receivedTraffic24h:
                monitor.range = .day
                monitor.filter = .all
            case .denied24h:
                monitor.range = .day
                monitor.filter = .denied
            case .stalled:
                // In the main window, which has the Map too: the one of the Map shows no message.
                linkMessage = tr("OpenConnection cannot list connections that are stuck. Here is the Map instead.")
                open(.activity)
                return action
            }
            open(.monitor)
        case .rules(let item, _): open(.rules(item))
        case .profile(let name):
            if let p = repository.profiles.first(where: { $0.name == name }) {
                open(.rules(.profile(p.id)))
            } else {
                refuseLink(tr("No profile named “%@”.", name))
            }
        case .group(let digest): open(.groupNamed(digest))
        case .settings(let pane):
            if let pane { settingsPane = pane }
            openSettings()
        case .welcome: open(.welcome)
        case .subscribe(let u): open(.subscriptions(offering: u))
        case .importRules(let u):
            refuseLink(tr("Importing rules from %@ is not supported yet. Download the file and use Import Rules.", u.host ?? tr("a link")))
        case .unsupported(let what): refuseLink(tr("This link is not supported: %@.", what))
        }
        return action
    }
}
