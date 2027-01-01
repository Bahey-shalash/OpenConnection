import Foundation
import PolicyService
import PolicyWire
import Testing

@testable import DaemonHost

extension HostIntegrationTests {
    /// Before, only the open app switched protection on again, and up to a minute late.
    @Test("a pause ends at its time in the service, without the app, and costs no wakeup before or after", arguments: [false, true], [false, true])
    func aPauseEndsWithoutTheApp(clockIsSetBack: Bool, macSleeps: Bool) async throws {
        let f = try await fixture()
        let configuration = f.runtime.configuration
        let service = PauseEnd(configuration: configuration, changes: f.runtime.changes, clock: f.clock.manual)
        service.start()
        await f.clock.manual.waitForSleepers(1)
        #expect(f.clock.manual.secondsUntilNextWake == nil, "without a pause nothing is due")

        let end = f.clock.now.addingTimeInterval(900).formatted(.iso8601)
        let paused = #"{"schema":1,"settings":{"general":{"filterEnabled":false,"filterResumesAt":"\#(end)"}}}"#
        let revision = await configuration.settings().revision
        _ = try await configuration.updateSettings(SettingsChange(expectedRevision: revision, data: Data(paused.utf8)), as: .internal)
        await f.clock.manual.waitForNextWake(in: 900)
        #expect(await f.runtime.policy.currentControls().filterEnabled == false)

        // The person asked for fifteen minutes: a clock that is set back meanwhile must not make a day of them.
        if clockIsSetBack { f.clock.manual.setWallClock(to: f.clock.now.addingTimeInterval(-86_400)) }
        if macSleeps { f.clock.manual.sleepMac(for: 900) } else { f.clock.advance(900) }
        // The service works on its own task: up to five seconds of real time for it.
        for _ in 0..<5_000 where await configuration.enforcedSettings().filterResumesAt != nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(await f.runtime.policy.currentControls().filterEnabled)
        #expect(await configuration.enforcedSettings().filterResumesAt == nil)
        await f.clock.manual.waitForNextWake(in: nil)
        await service.stop()
    }
}
