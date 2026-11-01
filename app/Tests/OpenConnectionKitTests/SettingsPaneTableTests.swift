import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The one list of settings panes, and the one list of the modes and verdicts the pickers offer.
final class SettingsPaneTableTests: XCTestCase {
    func testEveryPaneIsATabOrIsHostedInOne() {
        let tabs = SettingsPane.tabs.map(\.pane)
        XCTAssertEqual(Set(tabs).count, tabs.count, "no pane has two tabs")
        for pane in SettingsPane.allCases {
            XCTAssertTrue(tabs.contains(pane) != (SettingsPane.hostedIn[pane] != nil), "\(pane) is a tab or hosted, not both and not neither")
            XCTAssertTrue(tabs.contains(pane.tab), "the tab of \(pane) exists")
        }
        XCTAssertEqual(SettingsPane.hotKeys.tab, .controlCenter)
    }
    func testTheTabsKeepTheirOrderTitlesSymbolsAndHeights() {
        XCTAssertEqual(
            SettingsPane.tabs.map(\.title),
            ["General", "Control Center", "Alert", "Monitor", "Profiles", "Security", "DNS", "Notifications", "Update", "Advanced"])
        XCTAssertEqual(SettingsPane.tabs.map(\.height), [680, 560, 700, 760, 700, 760, 720, 780, 600, 760])
        XCTAssertEqual(
            SettingsPane.tabs.map(\.symbol),
            [
                "gearshape", "menubar.rectangle", "bell.badge", "chart.xyaxis.line", "person.crop.square", "lock", "lock.shield", "bell",
                "arrow.down.circle", "gearshape.2"
            ])
        XCTAssertEqual(SettingsPane.hotKeys.height, SettingsPane.controlCenter.height, "a hosted pane shows in its host's window")
    }
    func testEveryTabTitleIsInTheCatalogueWithGerman() throws {
        let catalogue = try ShippedCatalogue.load()
        for tab in SettingsPane.tabs {
            XCTAssertNotNil(catalogue.text(tab.title, language: "de"), "no German for \(tab.title)")
        }
    }
    func testLinkNamesNameEachPaneOnceAndMapToIt() {
        let all = SettingsPane.linkNames.values.flatMap { $0 }
        XCTAssertEqual(Set(all).count, all.count, "a link name belongs to one pane")
        for pane in SettingsPane.allCases { XCTAssertNotNil(SettingsPane.linkNames[pane], "\(pane) has link names") }
        XCTAssertEqual(SettingsPane.fromLink("APS"), .profiles)
        XCTAssertEqual(SettingsPane.fromLink("DNSEncryption"), .dns)
        XCTAssertEqual(SettingsPane.fromLink("hotkeys"), .hotKeys)
        XCTAssertEqual(SettingsPane.fromLink("controlCenter"), .controlCenter)
        XCTAssertNil(SettingsPane.fromLink("nonsense"))
    }

    func testTheModePickersOfferEveryModeInOrderAndEachModeHasAVerdict() {
        XCTAssertEqual(OperationMode.allCases, [.interactive, .silentAllow, .silentDeny])
        XCTAssertEqual(OperationMode.allCases.map(\.verdict), [.ask, .allow, .deny])
        XCTAssertEqual(OperationMode.allCases.map(\.shortTitle), ["Ask", "Allow", "Block"])
        XCTAssertEqual(OperationMode.allCases.map(\.symbol), ["bell.fill", "checkmark", "hand.raised.fill"])
        XCTAssertEqual(Action.allCases, [.allow, .deny, .ask])
    }
    func testVerdictTintsAreTheThemeTokens() {
        XCTAssertEqual(Action.allow.tint, Theme.allow)
        XCTAssertEqual(Action.deny.tint, Theme.deny)
        XCTAssertEqual(Action.ask.tint, Theme.ask)
        XCTAssertEqual(OperationMode.silentDeny.verdict.tint, Theme.deny)
    }
    func testGroupBlocklistAndProfileKeepTheirColours() {
        XCTAssertEqual(Theme.Kind.allCases, [.group, .blocklist, .profile])
        XCTAssertEqual(Theme.Kind.group.tint, .teal)
        XCTAssertEqual(Theme.Kind.blocklist.tint, .red)
        XCTAssertEqual(Theme.Kind.profile.tint, .indigo)
    }
}
