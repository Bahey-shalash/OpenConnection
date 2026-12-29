import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// BUG-MDL-14: a settings envelope from the service that this build could not decode was replaced by the local settings.
extension ConfigurationMirrorTests {
    private var newerEnvelope: Data { Data(#"{"schema":2,"values":{"security":"from a newer build"}}"#.utf8) }

    /// Pins invariants.md D26: settings that the service holds and this build cannot read are never replaced by the local ones.
    @Test("settings the service holds and the app cannot read are never replaced")
    func settingsTheServiceHoldsAndTheAppCannotReadAreNeverReplaced() async throws {
        let backend = FakeBackend()
        await backend.holdSettings(newerEnvelope)
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        #expect(store.isRemote)
        #expect(store.syncMessage != nil, "the user is told that the service's settings were not read")
        store.settings.alert.timeoutSeconds = 77
        store.mirror.settingsSync.schedule()
        #expect(store.mirror.settingsSync.task == nil, "no push is scheduled over settings that were not read")
        #expect(clock.sleeperCount == 0)
        await store.pushSettingsNow()
        let data = await backend.settingsData
        let revision = await backend.settingsRevision
        #expect(data == newerEnvelope)
        #expect(revision == 0, "nothing was pushed")
    }

    @Test("settings of a newer schema are not read even when they look like ours")
    func settingsOfANewerSchemaAreNotRead() throws {
        var newer = SettingsEnvelope(settings: AppSettings(), groups: [:], rules: [:])
        _ = try SettingsEnvelope.decode(newer.encoded())
        newer.schema = SettingsEnvelope.schemaVersion + 1
        let data = try newer.encoded()
        #expect(throws: (any Error).self) { try SettingsEnvelope.decode(data) }
    }

    @Test("an empty service still gets the local settings")
    func emptyServiceStillGetsTheLocalSettings() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        store.settings.alert.timeoutSeconds = 55
        await store.attach(backend)
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await backend.settingsRevision
        #expect(revision > 0, "first use: the service holds no settings, so ours are sent")
        #expect(store.syncMessage == nil)
    }

    @Test("detaching lifts the hold so a later attach can seed an empty service")
    func detachingLiftsTheHoldSoALaterAttachCanSeedAnEmptyService() async throws {
        let backend = FakeBackend()
        await backend.holdSettings(newerEnvelope)
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        store.detach()
        let empty = FakeBackend()
        await empty.setPush(false)
        await store.attach(empty)
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await empty.settingsRevision
        #expect(revision > 0)
    }
}
