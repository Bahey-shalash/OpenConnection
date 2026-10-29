import Clocks
import Foundation
import PortsTestSupport
import Synchronization
import XCTest
@testable import DaemonHost

/// Pins the pieces the host is composed of: the feature decisions as a pure value of the settings, the order the registered services start and
/// stop in, and the loop both schedulers run on.
final class HostCompositionTests: XCTestCase {
    private func settings(
        subscriptions: Bool? = nil, discovery: Bool? = nil, geo: Bool? = nil, geoUpdates: Bool? = nil, protection: Bool? = nil
    ) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: "/private/tmp/oc-composition/configuration.enc",
            historyPath: "/private/tmp/oc-composition/history.enc", keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            subscriptionsEnabled: subscriptions, networkDiscoveryEnabled: discovery, applicationChangeProtection: protection, geoEnabled: geo,
            geoUpdatesEnabled: geoUpdates)
    }

    /// With no switch set, everything is on except geolocation updates.
    func testFeaturesDefaultToEverythingOnAndGeoUpdatesOff() {
        let features = HostFeatures(settings: settings())
        XCTAssertEqual(features, HostFeatures())
        XCTAssertTrue(features.applicationChangeProtection)
        XCTAssertTrue(features.networkDiscovery)
        XCTAssertTrue(features.subscriptions)
        XCTAssertTrue(features.geo)
        XCTAssertFalse(features.geoUpdates)
    }

    /// Each switch turns off only its own feature, and geolocation updates need locations as well as their own switch.
    func testEachSwitchTurnsOffItsOwnFeature() {
        XCTAssertFalse(HostFeatures(settings: settings(subscriptions: false)).subscriptions)
        XCTAssertFalse(HostFeatures(settings: settings(discovery: false)).networkDiscovery)
        XCTAssertFalse(HostFeatures(settings: settings(protection: false)).applicationChangeProtection)
        XCTAssertTrue(HostFeatures(settings: settings(subscriptions: false, discovery: false, protection: false)).geo)
        XCTAssertTrue(HostFeatures(settings: settings(geo: true, geoUpdates: true)).geoUpdates)
        XCTAssertFalse(HostFeatures(settings: settings(geo: false, geoUpdates: true)).geoUpdates)
        XCTAssertFalse(HostFeatures(settings: settings(geo: false)).geo)
    }

    /// The catalog lists the enabled features only, in the order the services start.
    func testTheCatalogListsTheEnabledFeaturesInOrder() {
        XCTAssertEqual(HostFeatureCatalog.enabled(HostFeatures()).count, 3)
        var off = HostFeatures()
        off.subscriptions = false
        XCTAssertEqual(HostFeatureCatalog.enabled(off).count, 2)
        off.networkDiscovery = false
        off.geo = false
        XCTAssertEqual(HostFeatureCatalog.enabled(off).count, 0)
    }

    private final class Journal: Sendable {
        private let lines = Mutex<[String]>([])
        func add(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    private struct Recording: HostService {
        let name: String
        let journal: Journal
        func start() async { journal.add("start \(name)") }
        func stop() async { journal.add("stop \(name)") }
    }

    /// The services start and stop in the order they were registered, and parts are found by their type.
    func testServicesStartAndStopInRegistrationOrderAndPartsAreFoundByType() async {
        let journal = Journal()
        var services = HostServices()
        services.register(Recording(name: "ticker", journal: journal))
        services.provide(7)
        XCTAssertEqual(services.part(Int.self), 7)
        XCTAssertNil(services.part(String.self))
        XCTAssertNotNil(services.part(Recording.self))
        await services.startAll()
        await services.stopAll()
        XCTAssertEqual(journal.all, ["start ticker", "stop ticker"])
    }

    /// The loop starts its body once, sleeps on the clock, and `wake` ends one sleep early without stopping the loop.
    func testTheLoopStartsOnceSleepsAndWakes() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        let passes = Mutex(0)
        loop.start {
            while !Task.isCancelled {
                passes.withLock { $0 += 1 }
                await loop.sleep(until: clock.now().addingTimeInterval(3600))
            }
        }
        loop.start { passes.withLock { $0 += 100 } }
        XCTAssertTrue(loop.isRunning)
        await clock.waitForSleepers(1)
        XCTAssertEqual(passes.withLock { $0 }, 1, "a second start while running does nothing")
        loop.wake()
        await clock.waitForSleepers(1)
        XCTAssertEqual(passes.withLock { $0 }, 2)
        clock.advance(by: 3600)
        await clock.waitForSleepers(1)
        XCTAssertEqual(passes.withLock { $0 }, 3)
        await loop.stop()
        XCTAssertFalse(loop.isRunning)
    }

    /// A stop right after the start returns without waiting out the sleep.
    func testTheLoopStopsWithoutWaitingOutTheSleep() async {
        let clock = ManualClock()
        let loop = ScheduledLoop(clock: clock)
        loop.start { await loop.sleep(until: clock.now().addingTimeInterval(86_400)) }
        await loop.stop()
        XCTAssertFalse(loop.isRunning)
    }
}
