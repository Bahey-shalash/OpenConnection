import Foundation

/// The panes of the settings window. The tables below say how the window shows each one.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, controlCenter, alert, monitor, profiles, security, dns, notifications, update, hotKeys, advanced
    public var id: String { rawValue }

    /// One tab of the settings window: its label, its symbol and the height of the window while it shows.
    public struct Tab: Identifiable, Sendable {
        public let pane: SettingsPane
        public let title: String
        public let symbol: String
        public let height: Double
        public var id: SettingsPane { pane }
    }

    /// The tabs, in the order the window lists them.
    public static let tabs: [Tab] = [
        Tab(pane: .general, title: "General", symbol: "gearshape", height: 680),
        Tab(pane: .controlCenter, title: "Control Center", symbol: "menubar.rectangle", height: 560),
        Tab(pane: .alert, title: "Alert", symbol: "bell.badge", height: 700),
        Tab(pane: .monitor, title: "Monitor", symbol: "chart.xyaxis.line", height: 760),
        Tab(pane: .profiles, title: "Profiles", symbol: "person.crop.square", height: 700),
        Tab(pane: .security, title: "Security", symbol: "lock", height: 760),
        Tab(pane: .dns, title: "DNS", symbol: "lock.shield", height: 720),
        Tab(pane: .notifications, title: "Notifications", symbol: "bell", height: 780),
        Tab(pane: .update, title: "Update", symbol: "arrow.down.circle", height: 600),
        Tab(pane: .advanced, title: "Advanced", symbol: "gearshape.2", height: 760)
    ]

    /// Panes that have no tab of their own: where their settings live. The hot keys are set in the Control Center and Monitor panes.
    public static let hostedIn: [SettingsPane: SettingsPane] = [.hotKeys: .controlCenter]

    /// The words a link may use for each pane (`openconnection://configuration/open-settings?id=...`), in lower case. The vendor-style
    /// names map onto our panes.
    public static let linkNames: [SettingsPane: [String]] = [
        .general: ["general"], .controlCenter: ["controlcenter"], .alert: ["alert"], .monitor: ["monitor"], .profiles: ["profiles", "aps"],
        .security: ["security"], .dns: ["dns", "dnsencryption"], .notifications: ["notifications"], .update: ["update"], .hotKeys: ["hotkeys"],
        .advanced: ["advanced"]
    ]

    /// The tab that shows this pane.
    public var tab: SettingsPane { Self.hostedIn[self] ?? self }
    /// The tab's entry in the table.
    public var tabEntry: Tab? { Self.tabs.first { $0.pane == tab } }
    /// The height of the settings window while this pane shows.
    public var height: Double { tabEntry?.height ?? 600 }

    static func fromLink(_ text: String) -> SettingsPane? {
        let name = text.lowercased()
        return Self.allCases.first { Self.linkNames[$0]?.contains(name) == true }
    }
}
