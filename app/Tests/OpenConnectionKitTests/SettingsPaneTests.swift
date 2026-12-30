import Testing

@testable import OpenConnectionKit

/// The one list of settings panes: their tabs, titles, heights and the names links use for them.
struct SettingsPaneTests {
    @Test("no pane has two tabs, and a pane without a tab shows in its host")
    func noPaneHasTwoTabsAndAPaneWithoutATabShowsInItsHost() {
        let tabs = SettingsPane.tabs.map(\.pane)
        #expect(Set(tabs).count == tabs.count, "no pane has two tabs")
        #expect([SettingsPane.controlCenter, .hotKeys, .update].allSatisfy { $0.tab == .general })
        #expect(SettingsPane.notifications.tab == .alert)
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
                "General", "Questions", "History", "Profiles", "DNS", "Security", "Advanced"
            ])
        #expect(SettingsPane.tabs.map(\.height) == [700, 700, 760, 560, 720, 760, 760])
        #expect(
            SettingsPane.tabs.map(\.symbol) == [
                "gearshape", "questionmark.bubble", "clock.arrow.circlepath", "person.crop.square", "character.book.closed", "lock", "gearshape.2"
            ])
        #expect(SettingsPane.hotKeys.height == SettingsPane.general.height, "a hosted pane shows in its host's window")
    }

    @Test("a pane fits between the menu bar and the Dock of a small screen, and keeps its height on a large one")
    func paneFitsASmallScreen() {
        #expect(SettingsPane.dns.height(inVisibleHeight: 690) == 586)
        #expect(SettingsPane.dns.height(inVisibleHeight: 1_200) == SettingsPane.dns.height)
        #expect(SettingsPane.dns.height(inVisibleHeight: 100) == 320, "never so low that nothing can be read")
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
