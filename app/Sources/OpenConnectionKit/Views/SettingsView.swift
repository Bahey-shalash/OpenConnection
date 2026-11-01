import SwiftUI

/// The settings window: a toolbar of panes (icon + label), each pane a centered form. Layout follows the reference screenshots
/// (20-settings-*); the symbols and colors are ours. Hot keys live in the Control Center and Monitor panes. The tabs come from
/// `SettingsPane.tabs`; the window shows the pane in `Navigator.settingsPane`.
public struct SettingsView: View {
    @Environment(Navigator.self) private var navigator
    public var body: some View {
        TabView(selection: Binding(get: { navigator.settingsPane.tab }, set: { navigator.settingsPane = $0 })) {
            ForEach(SettingsPane.tabs) { tab in
                pane(tab.pane).tabItem { Label(tr(tab.title), systemImage: tab.symbol) }.tag(tab.pane)
            }
        }
    }
    /// The form of each tab. A pane without a tab of its own has no form here (see `SettingsPane.hostedIn`).
    @ViewBuilder private func pane(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general: GeneralPane()
        case .controlCenter, .hotKeys: ControlCenterPane()
        case .alert: AlertPane()
        case .monitor: MonitorPane()
        case .profiles: ProfilesPane()
        case .security: SecurityPane()
        case .dns: DNSPane()
        case .notifications: NotificationsPane()
        case .update: UpdatePane()
        case .advanced: AdvancedPane()
        }
    }
}
