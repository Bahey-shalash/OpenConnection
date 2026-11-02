import Testing

@testable import OpenConnectionKit

/// The one list of settings panes: their tabs, titles, heights and the names links use for them.
struct SettingsPaneTests {
    @Test("no pane has two tabs and the hotkeys pane is hosted in Control Center")
    func noPaneHasTwoTabsAndTheHotKeysPaneIsHostedInControlCenter() {
        let tabs = SettingsPane.tabs.map(\.pane)
        #expect(Set(tabs).count == tabs.count, "no pane has two tabs")
        #expect(SettingsPane.hotKeys.tab == .controlCenter)
    }

    @Test("every pane is a tab or is hosted in one, and its tab exists", arguments: SettingsPane.allCases)
    func everyPaneIsATabOrIsHostedInOneAndItsTabExists(pane: SettingsPane) {
        let tabs = SettingsPane.tabs.map(\.pane)
        #expect(tabs.contains(pane) != (SettingsPane.hostedIn[pane] != nil), "\(pane) is a tab or hosted, not both and not neither")
        #expect(tabs.contains(pane.tab), "the tab of \(pane) exists")
    }

    @Test("the tabs keep their order, titles, symbols and heights")
    func tabsKeepTheirOrderTitlesSymbolsAndHeights() {
        #expect(
            SettingsPane.tabs.map(\.title) == [
                "General", "Control Center", "Alert", "Monitor", "Profiles", "Security", "DNS", "Notifications", "Update", "Advanced"
            ])
        #expect(SettingsPane.tabs.map(\.height) == [680, 560, 700, 760, 700, 760, 720, 780, 600, 760])
        #expect(
            SettingsPane.tabs.map(\.symbol) == [
                "gearshape", "menubar.rectangle", "bell.badge", "chart.xyaxis.line", "person.crop.square", "lock", "lock.shield", "bell",
                "arrow.down.circle", "gearshape.2"
            ])
        #expect(SettingsPane.hotKeys.height == SettingsPane.controlCenter.height, "a hosted pane shows in its host's window")
    }

    @Test("a tab title is in the catalogue with a German text", arguments: SettingsPane.tabs.map(\.title))
    func tabTitleIsInTheCatalogueWithAGermanText(title: String) throws {
        let catalogue = try ShippedCatalogue.cached()
        #expect(catalogue.text(title, language: "de") != nil, "no German for \(title)")
    }

    @Test("a link name belongs to one pane and maps to it")
    func linkNameBelongsToOnePaneAndMapsToIt() {
        let all = SettingsPane.linkNames.values.flatMap { $0 }
        #expect(Set(all).count == all.count, "a link name belongs to one pane")
        #expect(SettingsPane.fromLink("APS") == .profiles)
        #expect(SettingsPane.fromLink("DNSEncryption") == .dns)
        #expect(SettingsPane.fromLink("hotkeys") == .hotKeys)
        #expect(SettingsPane.fromLink("controlCenter") == .controlCenter)
        #expect(SettingsPane.fromLink("nonsense") == nil)
    }

    @Test("every pane has link names", arguments: SettingsPane.allCases)
    func everyPaneHasLinkNames(pane: SettingsPane) {
        #expect(SettingsPane.linkNames[pane] != nil, "\(pane) has link names")
    }
}
