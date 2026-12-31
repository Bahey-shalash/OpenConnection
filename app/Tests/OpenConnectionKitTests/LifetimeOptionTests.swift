import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The lifetime menus of the alert and of the settings.
struct LifetimeOptionTests {
    @Test("the alert and settings lists follow the order Little Snitch uses")
    func alertAndSettingsListsFollowTheMenuOrder() {
        let alert = LifetimeOption.alertOptions
        #expect(alert.first == .forever)
        #expect(alert.last == .once)
        #expect(Array(alert[1...3]) == [.untilQuit, .untilLogout, .untilRestart])
        #expect(Array(alert[4...9]) == [60, 600, 7200, 86_400, 604_800, 2_592_000].map { .duration($0) })
        #expect(LifetimeOption.settingsOptions == Array(alert.dropLast()), "Settings has no Once")
        #expect(LifetimeOption.alertGroups.map(\.count) == [1, 3, 6, 1])
        #expect(LifetimeOption.settingsGroups.count == 3)
    }
}
