import Foundation

/// The panes of the settings window. The tables below say how the window shows each one.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, controlCenter, alert, monitor, profiles, security, dns, notifications, update, hotKeys, advanced
    public var id: String { rawValue }

    /// One tab of the settings window: its label, its symbol and the most the window grows to while it shows.
    public struct Tab: Identifiable, Sendable {
        public let pane: SettingsPane
        public let title: String
        public let symbol: String
        public let height: Double
        public var id: SettingsPane { pane }
    }

    /// The tabs, in the order the window lists them.
    public static let tabs: [Tab] = [
        Tab(pane: .general, title: "General", symbol: "gearshape", height: 700),
        Tab(pane: .alert, title: "Questions", symbol: "questionmark.bubble", height: 700),
        Tab(pane: .monitor, title: "History", symbol: "clock.arrow.circlepath", height: 760),
        Tab(pane: .profiles, title: "Profiles", symbol: "person.crop.square", height: 560),
        Tab(pane: .dns, title: "DNS", symbol: "character.book.closed", height: 720),
        Tab(pane: .security, title: "Security", symbol: "lock", height: 760),
        Tab(pane: .advanced, title: "Advanced", symbol: "gearshape.2", height: 760)
    ]

    /// Panes that have no tab of their own: where their settings live. Links and shortcuts may still name them.
    public static let hostedIn: [SettingsPane: SettingsPane] = [
        .controlCenter: .general, .hotKeys: .general, .update: .general, .notifications: .alert
    ]

    /// The words a link may use for each pane (`openconnection://configuration/open-settings?id=...`), in lower case. The names that
    /// Little Snitch links use map onto our panes.
    public static let linkNames: [SettingsPane: [String]] = [
        .general: ["general"], .controlCenter: ["controlcenter"], .alert: ["alert"], .monitor: ["monitor"], .profiles: ["profiles", "aps"],
        .security: ["security"], .dns: ["dns", "dnsencryption"], .notifications: ["notifications"], .update: ["update"], .hotKeys: ["hotkeys"],
        .advanced: ["advanced"]
    ]

    /// The tab that shows this pane.
    public var tab: SettingsPane { Self.hostedIn[self] ?? self }
    /// The tab's entry in the table.
    public var tabEntry: Tab? { Self.tabs.first { $0.pane == tab } }
    /// The most the settings window grows to for this pane. What is longer scrolls.
    public var height: Double { tabEntry?.height ?? 600 }

    /// The title bar and the row of tabs above the pane, and a little air below the window.
    private static let chrome: Double = 104
    /// The height that fits a screen with this much room between the menu bar and the Dock. A pane that is cut scrolls; a window that ran
    /// under the Dock hid its last sections, because the pane had nothing to scroll.
    func height(inVisibleHeight visible: Double) -> Double { min(height, max(320, visible - Self.chrome)) }

    static func fromLink(_ text: String) -> SettingsPane? {
        let name = text.lowercased()
        return Self.allCases.first { Self.linkNames[$0]?.contains(name) == true }
    }
}
