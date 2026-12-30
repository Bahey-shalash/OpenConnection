@testable import OpenConnectionKit
import PolicyCore
import PolicyWire
import Foundation
import PortsTestSupport
import Testing

/// The quick controls of the toolbar, the menu and the Control Center: one state shared with the settings.
@MainActor struct QuickControlsTests {
    /// Pins invariants.md U21: the banner follows `blockAllTraffic`, which the toolbar, the menu and the setting share.
    @Test("Block All Traffic is one setting shared by the toolbar, the menu and the settings")
    func blockAllTrafficIsOneSettingSharedByTheToolbarAndTheMenu() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        #expect(!model.controls.blockAllTraffic)
        #expect(!model.store.settings.general.blockAllTraffic)
        model.controls.blockAllTraffic = true
        #expect(model.store.settings.general.blockAllTraffic)
        model.store.settings.general.blockAllTraffic = false
        #expect(!model.controls.blockAllTraffic, "the setting and the switch are one state")
    }

    @Test("a filter that keeps blocking without its service says so and can be switched off")
    func aFilterThatKeepsBlockingCanBeSwitchedOff() async {
        let model = AppGraph.testing()
        var runs = true
        model.controls.filterRuns = { runs }
        model.controls.switchFilterOff = { runs = false }
        #expect(model.controls.protection == .noService)
        #expect(!model.controls.isHeldClosed, "nothing was blocked")
        model.controls.operationMode = .silentDeny
        #expect(model.controls.isHeldClosed)
        #expect(model.controls.protectionDetail != ProtectionState.noService.detail)
        #expect(model.home.headline == "Every new connection is blocked")
        model.controls.filterEnabled = false
        #expect(!model.controls.isHeldClosed, "a protection that is off keeps nothing blocked")
        model.controls.blockAllTraffic = true
        #expect(model.controls.isHeldClosed && !model.controls.canSwitch)
        await model.controls.letEverythingThrough()
        #expect(!model.controls.isHeldClosed)
        #expect(model.home.headline == "Your Mac is not protected")
    }

    @Test("protection that was switched off for a while turns itself on again, also when the app was away at that time")
    func aPauseEndsByItself() {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        let controls = graph.controls
        controls.pause(.quarterHour)
        #expect(!controls.filterEnabled)
        #expect(controls.resumesAt == clock.now().addingTimeInterval(900))
        #expect(graph.home.explanation.contains(clock.now().addingTimeInterval(900).formatted(date: .omitted, time: .shortened)), "the panel says when")
        clock.advance(by: 899)
        controls.resumeIfDue()
        #expect(!controls.filterEnabled, "not before its time")
        clock.advance(by: 5000)
        controls.resumeIfDue()
        #expect(controls.filterEnabled)
        #expect(graph.store.settings.general.filterResumesAt == nil)
    }

    @Test("switching protection off lets everything through, and blocking everything switches protection on")
    func offAndBlockEverythingExcludeEachOther() {
        let graph = AppGraph.testing()
        let controls = graph.controls
        controls.blockAllTraffic = true
        controls.pause(.hour)
        #expect(!controls.filterEnabled && !controls.blockAllTraffic, "off means off")
        controls.blockAllTraffic = true
        #expect(controls.filterEnabled && graph.store.settings.general.filterResumesAt == nil)
        controls.blockAllTraffic = false
        #expect(controls.filterEnabled)
    }

    @Test("the service hears of a pause and of its end")
    func thePauseReachesTheService() async throws {
        let clock = ManualClock()
        let backend = FakeBackend()
        let graph = AppGraph.testing(clock: clock)
        await graph.store.attach(backend)
        func filterAtTheService() async throws -> Bool {
            await graph.store.pushSettingsNow()
            return ServiceSettings(json: try await backend.settingsSnapshot().data).filterEnabled
        }
        graph.controls.pause(.quarterHour)
        #expect(try await !filterAtTheService())
        clock.advance(by: 901)
        graph.controls.resumeIfDue()
        #expect(try await filterAtTheService())
    }

    @Test("switched off by the switch, protection stays off; a pause taken back does too")
    func withoutAnEndItStaysOff() {
        let clock = ManualClock()
        let controls = AppGraph.testing(clock: clock).controls
        controls.filterEnabled = false
        #expect(controls.resumesAt == nil)
        controls.pause(.hour)
        controls.pause(nil)
        clock.advance(by: 90_000)
        controls.resumeIfDue()
        #expect(!controls.filterEnabled)
    }

    @Test("an old end does not switch protection on after it was switched on and off elsewhere")
    func anOldEndIsForgotten() {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        graph.controls.pause(.hour)
        graph.store.settings.general.filterEnabled = true  // by the command line tool, say
        graph.controls.resumeIfDue()
        graph.store.settings.general.filterEnabled = false
        clock.advance(by: 7200)
        graph.controls.resumeIfDue()
        #expect(!graph.controls.filterEnabled)
    }

    @Test("until morning is the next eight o'clock")
    func untilMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Zurich"))
        func at(_ day: Int, _ hour: Int) throws -> Date { try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))) }
        #expect(ProtectionPause.morning.end(from: try at(30, 22), calendar: calendar) == (try at(31, 8)))
        #expect(ProtectionPause.morning.end(from: try at(30, 2), calendar: calendar) == (try at(30, 8)))
    }

    @Test("the tiles drive the same state as the settings")
    func tilesDriveTheSameStateAsTheSettings() throws {
        let model = AppGraph.testing()
        let c = ProfileController(store: model.store)
        let p = try c.create(name: "Home", mode: .silentAllow)
        model.controls.activateProfile(p.id)
        #expect(model.controls.activeProfileName == "Home")
        #expect(model.controls.operationMode == .silentAllow)
        model.controls.operationMode = .silentDeny
        #expect(model.store.mode == .silentDeny)
        model.controls.filterEnabled = false
        #expect(!model.store.settings.general.filterEnabled)
        model.store.settings.security.allowProfileSwitching = false
        model.controls.activateProfile(nil)
        #expect(model.controls.notice != nil, "a locked profile switch is reported, not ignored")
        #expect(model.store.activeProfileID == p.id)
    }
}
