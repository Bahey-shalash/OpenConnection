import XCTest
import PolicyCore
import PortsTestSupport
@testable import OpenConnectionKit

extension FakeBackend {
    func holdSettings(_ data: Data) { settingsData = data }
}

/// BUG-MDL-14: a settings envelope from the service that this build could not decode was replaced by the local settings.
@MainActor final class UnreadableServiceSettingsAreNotOverwrittenTests: XCTestCase {
    private let newerEnvelope = Data(#"{"schema":2,"values":{"security":"from a newer build"}}"#.utf8)

    func testSettingsTheServiceHoldsAndWeCannotReadAreNeverReplaced() async throws {
        let backend = FakeBackend()
        await backend.holdSettings(newerEnvelope)
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        XCTAssertTrue(store.isRemote)
        XCTAssertNotNil(store.syncMessage, "the user is told that the service's settings were not read")
        store.settings.alert.timeoutSeconds = 77
        store.mirror.settingsSync.schedule()
        XCTAssertNil(store.mirror.settingsSync.task, "no push is scheduled over settings that were not read")
        XCTAssertEqual(clock.sleeperCount, 0)
        await store.pushSettingsNow()
        let data = await backend.settingsData
        let revision = await backend.settingsRevision
        XCTAssertEqual(data, newerEnvelope)
        XCTAssertEqual(revision, 0, "nothing was pushed")
    }
    func testAnEmptyServiceStillGetsTheLocalSettings() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        store.settings.alert.timeoutSeconds = 55
        await store.attach(backend)
        await clock.waitForSleepers()
        let push = try XCTUnwrap(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await backend.settingsRevision
        XCTAssertGreaterThan(revision, 0, "first use: the service holds no settings, so ours are sent")
        XCTAssertNil(store.syncMessage)
    }
    func testDetachingLiftsTheHoldSoALaterAttachCanSeedAnEmptyService() async throws {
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
        let push = try XCTUnwrap(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await empty.settingsRevision
        XCTAssertGreaterThan(revision, 0)
    }
}
