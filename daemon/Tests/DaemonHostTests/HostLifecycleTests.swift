import Foundation
import PolicyCore
import PolicyService
import PortsTestSupport
import ProcessIdentityBoundary
import TrafficStats
import XCTest
@testable import DaemonHost
import PolicyWire

/// Pins what the host does between `prepare`, `start` and `stop` that the integration suites reach only on the way: which optional services
/// exist and run for which switches, the order of the phases, and what `prepare` refuses before it builds anything.
final class HostLifecycleTests: XCTestCase {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(url)
        return url
    }

    private func settings(
        _ folder: URL, profile: String? = nil, subscriptions: Bool? = nil, discovery: Bool? = nil, geo: Bool? = nil, geoUpdates: Bool? = nil,
        applicationChangeProtection: Bool? = nil
    ) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            activeProfileID: profile, subscriptionsEnabled: subscriptions, networkDiscoveryEnabled: discovery,
            applicationChangeProtection: applicationChangeProtection, geoEnabled: geo, geoUpdatesEnabled: geoUpdates)
    }

    private func keys(_ settings: DaemonSettings) throws -> KeychainKeyProvider {
        try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
    }

    private func store(_ settings: DaemonSettings, keys: KeychainKeyProvider) async throws {
        let configuration = EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys)
        _ = try await configuration.save(Configuration(policy: Policy(rules: [])), keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
    }

    private func environment() -> HostEnvironment {
        var environment = HostEnvironment.testing()
        environment.networkSource = FakePathSource()
        environment.wifiNames = NoWiFiNames()
        environment.generationCounter = InMemoryGenerationCounter()
        return environment
    }

    private func overrideListeners() throws -> ListenerOverride {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        return ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
    }

    /// With every switch on, the host builds the online-list, network and geolocation-update services, and they run from `start` to `stop`.
    func testOptionalServicesExistForTheirSwitchesAndRunBetweenStartAndStop() async throws {
        let folder = try folder()
        let opts = settings(folder, geo: true, geoUpdates: true)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        let subscriptions = try XCTUnwrap(runtime.subscriptions)
        let discovery = try XCTUnwrap(runtime.discovery)
        let geoUpdates = try XCTUnwrap(runtime.geoUpdates)
        XCTAssertNotNil(runtime.subscriptionManager)
        XCTAssertNotNil(runtime.subscriptionUpdater)
        XCTAssertNotNil(runtime.geo)
        XCTAssertNotNil(runtime.geoStore)
        let before = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        XCTAssertEqual(before, [false, false, false], "preparing a host starts nothing")
        try await runtime.start(listeners: try overrideListeners())
        let during = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        XCTAssertEqual(during, [true, true, true])
        try await runtime.stop()
        let after = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        XCTAssertEqual(after, [false, false, false])
    }

    /// With the switches off, none of the optional services is built; geolocation updates stay off while locations are on, by default.
    func testSwitchedOffServicesAreNotBuiltAndGeoUpdatesAreOffByDefault() async throws {
        let folder = try folder()
        let off = settings(folder, subscriptions: false, discovery: false, geo: false)
        let provider = try keys(off)
        try await store(off, keys: provider)
        let none = try await DaemonRuntime.prepare(settings: off, keys: provider, environment: environment())
        XCTAssertNil(none.subscriptions)
        XCTAssertNil(none.subscriptionManager)
        XCTAssertNil(none.subscriptionUpdater)
        XCTAssertNil(none.discovery)
        XCTAssertNil(none.geo)
        XCTAssertNil(none.geoStore)
        XCTAssertNil(none.geoUpdates)
        let defaults = try await DaemonRuntime.prepare(settings: settings(folder), keys: provider, environment: environment())
        XCTAssertNotNil(defaults.subscriptions)
        XCTAssertNotNil(defaults.discovery)
        XCTAssertNotNil(defaults.geoStore)
        XCTAssertNil(defaults.geoUpdates, "updates are off unless geoUpdatesEnabled is set")
    }

    /// A host starts once: a second start is refused, and so is a start after stop, even on a host that never started.
    func testAHostStartsOnceAndNeverAfterStop() async throws {
        let folder = try folder()
        let opts = settings(folder)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let started = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        let before = await started.status()
        XCTAssertFalse(before.listenersActive)
        XCTAssertFalse(before.stoppingOrStopped)
        try await started.start(listeners: try overrideListeners())
        let running = await started.status()
        XCTAssertTrue(running.listenersActive)
        XCTAssertFalse(running.stoppingOrStopped)
        do {
            try await started.start(listeners: try overrideListeners())
            XCTFail("a second start was accepted")
        } catch { XCTAssertEqual(error as? DaemonHostError, .lifecycle("Daemon already started or stopped")) }
        try await started.stop()
        let stopped = await started.status()
        XCTAssertFalse(stopped.listenersActive)
        XCTAssertTrue(stopped.stoppingOrStopped)
        do {
            try await started.start(listeners: try overrideListeners())
            XCTFail("a start after stop was accepted")
        } catch { XCTAssertEqual(error as? DaemonHostError, .lifecycle("Daemon already started or stopped")) }
        let unstarted = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        try await unstarted.stop()
        do {
            try await unstarted.start(listeners: try overrideListeners())
            XCTFail("a never started host started after stop")
        } catch { XCTAssertEqual(error as? DaemonHostError, .lifecycle("Daemon already started or stopped")) }
    }

    /// `prepare` refuses a settings file whose configuration does not exist, and a profile the configuration does not have.
    func testPrepareRefusesAMissingConfigurationAndAnUnknownProfile() async throws {
        let folder = try folder()
        let opts = settings(folder)
        let provider = try keys(opts)
        do {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
            XCTFail("a missing configuration was accepted")
        } catch { XCTAssertEqual(error as? DaemonHostError, .configurationMissing) }
        try await store(opts, keys: provider)
        do {
            _ = try await DaemonRuntime.prepare(settings: settings(folder, profile: "unknown"), keys: provider, environment: environment())
            XCTFail("an unknown active profile was accepted")
        } catch {}
        _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
    }

    /// `prepare` refuses settings that fail validation before it reads any storage, and storage that group or others can write.
    func testPrepareRefusesInvalidSettingsAndUnsafeStorage() async throws {
        let folder = try folder()
        let opts = settings(folder)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let invalid = settings(folder, profile: nil)
        let broken = DaemonSettings(
            providerTeam: "*", providerBundleIdentifier: invalid.providerBundleIdentifier, agentTeam: invalid.agentTeam,
            agentBundleIdentifier: invalid.agentBundleIdentifier, providerMachService: invalid.providerMachService,
            agentMachService: invalid.agentMachService, configurationPath: invalid.configurationPath, historyPath: invalid.historyPath,
            keychainAccount: invalid.keychainAccount, keyIdentifier: invalid.keyIdentifier)
        do {
            _ = try await DaemonRuntime.prepare(settings: broken, keys: provider, environment: environment())
            XCTFail("invalid settings were accepted")
        } catch {}
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: opts.configurationPath)
        do {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
            XCTFail("a world-writable configuration was accepted")
        } catch { guard case .unsafePath? = error as? DaemonHostError else { return XCTFail("\(error)") } }
    }

    /// An archive of the history that already exists is loaded by `prepare` and replaced by the next checkpoint; one that does not decrypt
    /// stops the host (CC-DMN-06 a is open: the behaviour is recorded here, not decided).
    func testAnUnreadableHistoryArchiveStopsPreparation() async throws {
        let folder = try folder()
        let opts = settings(folder)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        try await runtime.flushHistory()
        _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        try Data("not an archive".utf8).write(to: URL(fileURLWithPath: opts.historyPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: opts.historyPath)
        do {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
            XCTFail("a damaged history archive was accepted")
        } catch {}
    }
}
