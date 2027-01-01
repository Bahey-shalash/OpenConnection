import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import PolicyService

/// `endPauseIfDue`: protection switched off for a while comes back without the app. Before, only the open app did that, once a minute.
extension ConfigurationServiceTests {
    /// `now` of the fixture is second 1000.
    private func paused(until time: String) -> String {
        #"{"schema":1,"settings":{"general":{"filterEnabled":false,"filterResumesAt":"\#(time)","later":[1]}},"other":"x"}"#
    }

    @Test("a pause that is over ends: the filter checks again, and only that changes in the saved settings")
    func aPauseThatIsOverEnds() async throws {
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:16:40Z"))
        #expect(await fixture.coordinator.currentControls().filterEnabled == false)
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.coordinator.currentControls().filterEnabled)
        #expect(await fixture.service.enforcedSettings().filterEnabled)
        let saved = try #require(try await fixture.settings.load())
        #expect(String(decoding: saved.data, as: UTF8.self) == #"{"other":"x","schema":1,"settings":{"general":{"filterEnabled":true,"later":[1]}}}"#)
        #expect(await fixture.service.settings().revision == saved.revision)
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.service.settings().revision == saved.revision, "there is nothing left to end")
    }

    @Test("a pause that goes on says when it ends and changes nothing")
    func aPauseThatGoesOnChangesNothing() async throws {
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:16:41Z"))
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 1_001))
        #expect(await fixture.coordinator.currentControls().filterEnabled == false)
    }

    @Test(
        "protection that is on, or off without an end, is left alone",
        arguments: [#""filterEnabled":true"#, #""filterEnabled":false"#, #""filterEnabled":false,"filterResumesAt":7"#]
    )
    func nothingElseIsTouched(general: String) async throws {
        let fixture = try await fixture(savedSettings: #"{"schema":1,"settings":{"general":{\#(general)}}}"#)
        let before = await fixture.service.settings()
        #expect(await fixture.service.endPauseIfDue() == nil)
        let after = await fixture.service.settings()
        #expect((after.revision, after.data) == (before.revision, before.data))
    }

    @Test("protection that was switched on before the end of a pause forgets that end, so it cannot cut the next one short")
    func anEndThatIsNotNeededIsForgotten() async throws {
        let fixture = try await fixture(savedSettings: #"{"schema":1,"settings":{"general":{"filterEnabled":true,"filterResumesAt":"1970-01-01T01:00:00Z"}}}"#)
        #expect(await fixture.service.endPauseIfDue() == nil)
        let settings = await fixture.service.enforcedSettings()
        #expect(settings.filterEnabled && settings.filterResumesAt == nil)
    }

    @Test("a pause whose end cannot be saved is over all the same, and is tried again")
    func anEndThatCannotBeSavedCountsAllTheSame() async throws {
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:00:01Z"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.directory.path)
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 1_060))
        #expect(await fixture.coordinator.currentControls().filterEnabled)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.directory.path)
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.service.enforcedSettings().filterEnabled)
    }

    @Test("a pause lasts as long as it was meant to when the clock is set back meanwhile")
    func aClockSetBackDoesNotStretchAPause() async throws {
        let clock = ManualClock(now: now)
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:31:40Z"), clock: clock)
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 1_900))
        clock.advance(by: 300)
        clock.setWallClock(to: now.addingTimeInterval(-86_400))
        #expect(await fixture.service.endPauseIfDue() == clock.now().addingTimeInterval(600), "a third of it is over")
        #expect(await fixture.coordinator.currentControls().filterEnabled == false)
        clock.advance(by: 600)
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.service.enforcedSettings().filterEnabled)
        #expect(await fixture.coordinator.currentControls().filterEnabled)
    }

    @Test("the time a Mac sleeps counts for a pause when the clock was set back")
    func aPauseEndsDuringSleep() async throws {
        let clock = ManualClock(now: now)
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:31:40Z"), clock: clock)
        _ = await fixture.service.endPauseIfDue()
        clock.setWallClock(to: now.addingTimeInterval(-86_400))
        clock.sleepMac(for: 300)
        #expect(await fixture.service.endPauseIfDue() == clock.now().addingTimeInterval(600), "a third of it is over")
        clock.sleepMac(for: 600)
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.coordinator.currentControls().filterEnabled)
    }

    @Test("a pause ends at its date when the clock is set forward past it")
    func aClockSetForwardEndsAPause() async throws {
        let clock = ManualClock(now: now)
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:31:40Z"), clock: clock)
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 1_900))
        clock.setWallClock(to: Date(timeIntervalSince1970: 1_900))
        #expect(await fixture.service.endPauseIfDue() == nil)
        #expect(await fixture.coordinator.currentControls().filterEnabled)
    }

    @Test("a pause that the person makes longer is measured anew")
    func aLongerPauseIsNotCutShort() async throws {
        let clock = ManualClock(now: now)
        let fixture = try await fixture(savedSettings: paused(until: "1970-01-01T00:31:40Z"), clock: clock)
        _ = await fixture.service.endPauseIfDue()
        clock.advance(by: 800)
        let longer = SettingsChange(expectedRevision: await fixture.service.settings().revision, data: Data(paused(until: "1970-01-01T01:00:00Z").utf8))
        _ = try await fixture.service.updateSettings(longer)
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 3_600))
        clock.advance(by: 100)
        #expect(await fixture.service.endPauseIfDue() == Date(timeIntervalSince1970: 3_600))
        #expect(await fixture.coordinator.currentControls().filterEnabled == false)
    }
}
