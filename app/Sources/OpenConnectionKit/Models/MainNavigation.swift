import Foundation

/// The app's windows, by the id their scene declares.
public enum AppWindow: String, Sendable {
    case main, about, monitor, dnsDashboard = "dns-dashboard", dnsLog = "dns-log", controlCenter = "controlcenter", alert
    public var id: String { rawValue }
}

/// The tabs of the System page.
public enum StatusTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case components, service, simulation
    public var id: String { rawValue }
}

/// A page of the main window: one sidebar row, or a page shown under one (Subscriptions under Blocklists).
public enum MainSection: Codable, Hashable, Sendable {
    case home, activity, apps, destinations, alerts, rules, blocklists, subscriptions, dns, profiles, status
}

/// Everywhere the main window can be asked to go. Links, shortcuts, menus and views all ask with this one type, through `Navigator`.
public enum MainDestination: Hashable, Sendable {
    case home, activity, destinations, alerts, blocklists, dns, profiles
    /// A page as it was left, like a click on its row in the sidebar.
    case page(MainSection)
    /// The first page of a sidebar row, without what a link picked there.
    case top(of: MainSection)
    /// The Apps page, showing one app when its program path is given.
    case apps(String? = nil)
    /// A rule category, with the text the list should search for when one is asked for ("Show Rules" of a program).
    case rules(RuleSidebarItem = .all, search: String? = nil)
    /// A rule group or blocklist by name or id, as a link gives it. The window looks it up when it takes the request.
    case groupNamed(String)
    /// The Subscriptions page, offering an address from a subscribe link.
    case subscriptions(offering: URL? = nil)
    case status(StatusTab = .components)
    /// The welcome tour, over whichever section is showing.
    case welcome
    /// The page before this one, and the one Back was pressed on.
    case back, forward

    /// The one mapper from the developer switch's section names (OPENCONNECTION_START_SECTION). Anything else starts at Home.
    public init(launchSection name: String?) {
        switch name {
        case "activity", "map": self = .activity
        case "apps": self = .apps()
        case "alerts": self = .alerts
        case "simulation": self = .status(.simulation)
        case "service": self = .status(.service)
        case "setup": self = .status(.components)
        case "subscriptions": self = .subscriptions()
        case "destinations": self = .destinations
        case "blocklists": self = .blocklists
        case "dns": self = .dns
        case "profiles": self = .profiles
        case "maintenance": self = .rules(.maintenance(.noIdentityCheck))
        case "unused": self = .rules(.maintenance(.unused))
        case "suggestions": self = .rules(.suggestion(.alertTimeout))
        case "denied": self = .rules(.denied)
        case "unapproved": self = .rules(.unapproved)
        case "proposed": self = .rules(.proposed)
        case "temporary": self = .rules(.temporary)
        case "all", "rules": self = .rules(.all)
        case "active": self = .rules(.active)
        default: self = .home
        }
    }
}

/// Where one main window is: the page, the Rules and Status tabs it remembers while another page shows, and what its rules list and
/// tour still have to take. The window keeps it as its own state, and `Navigator.leftAt` remembers it for when the window opens again.
public struct MainLocation: Codable, Equatable, Sendable {
    public private(set) var section: MainSection = .home
    public var ruleScope: RuleSidebarItem = .all
    public var statusTab: StatusTab = .components
    /// Search text for the rules list. The list takes it and clears it.
    public var ruleSearch: String?
    /// The app the Apps page shows on the right.
    public var selectedApp: String?
    public var showTour = false

    public init(start: MainDestination = .home) { go(start) }

    /// Moves to a destination. A group by name goes through `Navigator`, which looks it up.
    public mutating func go(_ destination: MainDestination) {
        switch destination {
        case .page(let page): selectRow(page)
        case .top(let row):
            section = row
            if row == .rules { ruleScope = .all }
        case .home: section = .home
        case .activity: section = .activity
        case .apps(let path):
            if let path { selectedApp = path }
            section = .apps
        case .destinations: section = .destinations
        case .alerts: section = .alerts
        case .blocklists: section = .blocklists
        case .dns: section = .dns
        case .profiles: section = .profiles
        case .subscriptions: section = .subscriptions
        case .rules(let item, let search):
            ruleScope = item
            section = .rules
            if let search { ruleSearch = search }
        case .status(let tab):
            statusTab = tab
            section = .status
        case .welcome: showTour = true
        // Navigator knows the group and the way back.
        case .groupNamed, .back, .forward: break
        }
    }

    /// The page with the parts and the buttons that turn them on.
    var showsParts: Bool { section == .status && statusTab == .components }
    /// The row the sidebar highlights: Subscriptions sits under Blocklists.
    public var sidebarRow: MainSection { section == .subscriptions ? .blocklists : section }
    /// A click on a sidebar row. Rules and Status come back on the tab they were left on.
    public mutating func selectRow(_ row: MainSection) { section = row }
}

extension AppsScreenModel {
    /// Where an app that was dropped on "Apps" leads: from the Finder it comes as its bundle, and the page knows it by its program. One that cannot
    /// run opens the page too, which says so.
    func page(forDropped app: String) -> MainDestination { .apps(show(app: app)) }
}

/// Tells a click on the sidebar row that is chosen already from the click that has just chosen it: the list reports the choice first, and then the
/// same click ends on the row.
struct SidebarClicks {
    private var justChosen: MainSection?
    /// The list chose a row. With the arrow keys no click follows that would end on it.
    mutating func chose(_ row: MainSection, withKeys: Bool) { justChosen = withKeys ? nil : row }
    /// A click ended on a row while `current` is chosen. True when the row was chosen before that click.
    mutating func ended(on row: MainSection, current: MainSection) -> Bool {
        defer { justChosen = nil }
        return justChosen != row && current == row
    }
}
