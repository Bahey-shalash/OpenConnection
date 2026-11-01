import Foundation
import Observation

/// Where the app is asked to go: links and shortcuts come in here, and the windows and the main window's sections read the result.
@MainActor @Observable public final class Navigator {
    /// Set by "Show Rules" actions. The rules list takes it as its search text and clears it.
    public var ruleSearchRequest: String?
    /// Link and hot-key destinations. The main window consumes it.
    public var navigation: NavigationRequest?
    public var settingsPane: SettingsPane = .general
    /// Asks the host to open a window by id. Set when the scenes hand over their window actions.
    public var windowOpener: ((String) -> Void)?
    public var settingsOpener: (() -> Void)?
    public private(set) var linkMessage: String?
    /// An address from a subscribe link, offered to the Subscriptions page.
    public var pendingSubscriptionURL: URL?
    private let monitor: MonitorScreenModel
    private let store: RuleStore

    public init(monitor: MonitorScreenModel, store: RuleStore) {
        self.monitor = monitor
        self.store = store
    }

    /// Opens what a link asks for. Returns the action, or nil when the link is not ours.
    @discardableResult public func handle(_ url: URL) -> DeepLinkAction? {
        guard let action = DeepLink.parse(url) else { return nil }
        linkMessage = nil
        switch action {
        case .monitor(let focus):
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
            case .stalled: linkMessage = "Stalled connections are not tracked yet. The monitor was opened."
            }
            windowOpener?("monitor")
        case .rules(let item, _):
            navigation = NavigationRequest(target: .rules(item))
            windowOpener?("main")
        case .profile(let name):
            if let p = store.profiles.first(where: { $0.name == name }) {
                navigation = NavigationRequest(target: .profile(p.id))
                windowOpener?("main")
            } else {
                linkMessage = "No profile named “\(name)”."
            }
        case .group(let digest):
            navigation = NavigationRequest(target: .groupDigest(digest))
            windowOpener?("main")
        case .settings(let pane):
            if let pane { settingsPane = pane }
            settingsOpener?()
        case .welcome:
            navigation = NavigationRequest(target: .welcome)
            windowOpener?("main")
        case .subscribe(let u):
            navigation = NavigationRequest(target: .subscribe(u))
            windowOpener?("main")
        case .importRules(let u): linkMessage = "Importing rules from \(u.host ?? "a link") is not supported yet. Download the file and use Import Rules."
        case .unsupported(let what): linkMessage = "This link is not supported: \(what)."
        }
        return action
    }
}
