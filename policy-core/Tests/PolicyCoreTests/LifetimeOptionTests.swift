import Foundation
import Testing
@testable import PolicyCore

/// The vendor's lifetime menu (`LifetimeOption`) and its preset durations (`private research notes` section 1,
/// `private research notes`). Verdict on `.untilLogin`: a distinct stored value (3) that no menu offers.
struct LifetimeOptionTests {
    @Test("until login is a distinct value that no menu offers")
    func untilLoginIsADistinctValueThatNoMenuOffers() {
        #expect(LifetimeKind.untilLogin.vendorStoredValue != LifetimeKind.untilLogout.vendorStoredValue)
        #expect(!LifetimeKind.untilLogin.isOfferedByVendorMenus)
        #expect(!LifetimeKind.once.isOfferedByVendorMenus)
        for kind in [LifetimeKind.forever, .untilProcessExit, .untilDate, .untilLogout, .untilRestart] { #expect(kind.isOfferedByVendorMenus) }
        for option in LifetimeOption.alertOptions { #expect(option.kind != .untilLogin) }
        #expect(!LifetimeKind.selectableKinds.contains(.untilLogin))
        #expect(!LifetimeKind.selectableKinds.contains(.once))
        #expect(LifetimeOption(Lifetime(.untilLogin, token: "s")) == nil)
        // The menu entry "Until Logout" is stored as 4, never as 3.
        #expect(LifetimeOption.untilLogout.vendorStoredValue == 4)
        #expect(LifetimeOption.untilRestart.vendorStoredValue == 5)
        #expect(LifetimeOption.untilQuit.vendorStoredValue == 1)
        #expect(LifetimeOption.duration(60).vendorStoredValue == 2)
        #expect(LifetimeOption.forever.vendorStoredValue == 0)
        #expect(LifetimeOption.once.vendorStoredValue == nil)
    }

    @Test("the preset durations are the documented seconds")
    func presetDurationsAreTheDocumentedSeconds() {
        #expect(LifetimeDuration.oneMinute == 60)
        #expect(LifetimeDuration.tenMinutes == 600)
        #expect(LifetimeDuration.twoHours == 7_200)
        #expect(LifetimeDuration.oneDay == 86_400)
        #expect(LifetimeDuration.sevenDays == 604_800)
        #expect(LifetimeDuration.thirtyDays == 2_592_000)
        #expect(LifetimeDuration.presets == [60, 600, 7_200, 86_400, 604_800, 2_592_000])
        #expect(LifetimeDuration.presets == LifetimeDuration.presets.sorted())
    }

    @Test("the alert and settings menus list the documented options in order")
    func alertAndSettingsMenusListTheDocumentedOptionsInOrder() {
        #expect(
            LifetimeOption.alertOptions.map(\.title) == [
                "Forever", "Until Quit", "Until Logout", "Until Restart", "For 1 Minute", "For 10 Minutes", "For 2 Hours", "For 1 Day", "For 7 Days",
                "For 30 Days", "Once"
            ])
        #expect(LifetimeOption.settingsOptions == Array(LifetimeOption.alertOptions.dropLast()))
        #expect(!LifetimeOption.settingsOptions.contains(.once))
        #expect(LifetimeOption.alertGroups.map(\.count) == [1, 3, 6, 1])
        #expect(LifetimeOption.alertGroups.flatMap { $0 } == LifetimeOption.alertOptions)
        #expect(LifetimeOption.settingsGroups.flatMap { $0 } == LifetimeOption.settingsOptions)
        #expect(LifetimeOption.alertOptions.count == 11)
    }

    @Test("the alert menu has the documented tags")
    func alertMenuHasTheDocumentedTags() {
        #expect(LifetimeOption.alertOptions.map(\.menuTag) == [0, 1, 2, 3, -1, -10, -120, -1440, -10080, -43200, 100])
    }

    @Test("a menu tag gives its option back", arguments: LifetimeOption.alertOptions)
    func menuTagGivesItsOptionBack(option: LifetimeOption) {
        #expect(LifetimeOption(menuTag: option.menuTag) == option)
    }

    @Test("an unknown menu tag names no option", arguments: [4, 5, 99, 101, -2, -15, -43201, Int.min + 1])
    func unknownMenuTagNamesNoOption(tag: Int) {
        #expect(LifetimeOption(menuTag: tag) == nil)
    }

    @Test("an option builds its lifetime and an absolute date names no option")
    func optionBuildsItsLifetimeAndAnAbsoluteDateNamesNoOption() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(LifetimeOption.duration(LifetimeDuration.twoHours).lifetime(now: now).deadline == now.addingTimeInterval(7_200))
        #expect(LifetimeOption.duration(LifetimeDuration.twoHours).lifetime(now: now).kind == .untilDate)
        #expect(LifetimeOption.untilLogout.lifetime(now: now, token: "session").kind == .untilLogout)
        #expect(LifetimeOption.untilLogout.lifetime(now: now, token: "session").token == "session")
        #expect(LifetimeOption.untilQuit.lifetime(now: now).kind == .untilProcessExit)
        #expect(LifetimeOption.forever.lifetime(now: now).kind == .forever)
        #expect(LifetimeOption.once.lifetime(now: now).kind == .once)
        #expect(!LifetimeOption.once.createsStoredRule)
        #expect(LifetimeOption.untilQuit.createsStoredRule)
        #expect(LifetimeOption(Lifetime(.untilRestart, token: "b")) == .untilRestart)
        #expect(LifetimeOption(Lifetime(.untilDate, deadline: now)) == nil, "an absolute date does not name the preset that created it")
    }
}
