import SwiftUI

/// The settings window: what one sets once and forgets. Everything one changes during the day is on Home and in the menu bar panel instead.
/// The tabs come from `SettingsPane.tabs`; the window shows the pane in `Navigator.settingsPane`.
public struct SettingsView: View {
    @Environment(Navigator.self) private var navigator
    public var body: some View {
        TabView(selection: Binding(get: { navigator.settingsPane.tab }, set: { navigator.settingsPane = $0 })) {
            ForEach(SettingsPane.tabs) { tab in
                pane(tab.pane).tabItem {
                    Label {
                        Text(verbatim: tr(tab.title))
                    } icon: {
                        icon(of: tab)
                    }
                }.tag(tab.pane)
            }
        }
    }
    /// The tab's symbol, described by the tab's title. VoiceOver reads the description of the picture in this toolbar, not the word below
    /// it: a plain symbol said "selfie" for Profiles and nothing at all for General.
    private func icon(of tab: SettingsPane.Tab) -> Image {
        NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tr(tab.title)).map { Image(nsImage: $0) } ?? Image(systemName: tab.symbol)
    }
    /// The form of each tab. A pane without a tab of its own has no form here (see `SettingsPane.hostedIn`).
    @ViewBuilder private func pane(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general, .controlCenter, .hotKeys, .update: GeneralPane()
        case .alert, .notifications: AlertPane()
        case .monitor: MonitorPane()
        case .profiles: ProfilesPane()
        case .dns: DNSPane()
        case .security: SecurityPane()
        case .advanced: AdvancedPane()
        }
    }
}
