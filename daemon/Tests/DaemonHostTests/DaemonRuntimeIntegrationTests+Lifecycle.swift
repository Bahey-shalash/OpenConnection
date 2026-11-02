import Foundation
import PolicyCore
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// What the host does between `prepare`, `start` and `stop` that the other integration suites reach only on the way: which optional
/// services run for which switches and the order of the phases.
extension DaemonRuntimeIntegrationTests {
    private func settings(_ folder: URL, geo: Bool? = nil, geoUpdates: Bool? = nil) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            geoEnabled: geo, geoUpdatesEnabled: geoUpdates)
    }

    private func environment() -> HostEnvironment {
        var environment = HostEnvironment.testing()
        environment.networkSource = FakePathSource()
        environment.wifiNames = NoWiFiNames()
        environment.generationCounter = InMemoryGenerationCounter()
        return environment
    }

    private func prepared(_ opts: DaemonSettings) async throws -> (runtime: DaemonRuntime, keys: KeychainKeyProvider) {
        let provider = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: FixedKeychain())
        let configuration = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: provider)
        _ = try await configuration.save(Configuration(policy: Policy(rules: [])), keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        return (try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment()), provider)
    }

    /// With every switch on, the host builds the online-list, network and geolocation-update services, and they run from `start` to `stop`.
    @Test("the optional services exist for their switches and run between start and stop")
    func optionalServicesExistForTheirSwitchesAndRunBetweenStartAndStop() async throws {
        let opts = settings(try scratch.privateDirectory(), geo: true, geoUpdates: true)
        let (runtime, _) = try await prepared(opts)
        let subscriptions = try #require(runtime.subscriptions)
        let discovery = try #require(runtime.discovery)
        let geoUpdates = try #require(runtime.geoUpdates)
        #expect(runtime.subscriptionManager != nil)
        #expect(runtime.subscriptionUpdater != nil)
        #expect(runtime.geo != nil)
        #expect(runtime.geoStore != nil)
        let before = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        #expect(before == [false, false, false], "preparing a host starts nothing")
        try await runtime.start(listeners: try overrideListeners())
        let during = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        #expect(during == [true, true, true])
        try await runtime.stop()
        let after = [await subscriptions.isRunning, await discovery.isRunning, await geoUpdates.isRunning]
        #expect(after == [false, false, false])
    }

    /// A host starts once: a second start is refused, and so is a start after stop, even on a host that never started.
    @Test("a host starts once and never after stop")
    func hostStartsOnceAndNeverAfterStop() async throws {
        let opts = settings(try scratch.privateDirectory())
        let (started, provider) = try await prepared(opts)
        let before = await started.status()
        #expect(!before.listenersActive)
        #expect(!before.stoppingOrStopped)
        try await started.start(listeners: try overrideListeners())
        let running = await started.status()
        #expect(running.listenersActive)
        #expect(!running.stoppingOrStopped)
        await #expect(throws: DaemonHostError.lifecycle("Daemon already started or stopped"), "a second start was accepted") {
            try await started.start(listeners: try overrideListeners())
        }
        try await started.stop()
        let stopped = await started.status()
        #expect(!stopped.listenersActive)
        #expect(stopped.stoppingOrStopped)
        await #expect(throws: DaemonHostError.lifecycle("Daemon already started or stopped"), "a start after stop was accepted") {
            try await started.start(listeners: try overrideListeners())
        }
        let unstarted = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        try await unstarted.stop()
        await #expect(throws: DaemonHostError.lifecycle("Daemon already started or stopped"), "a never started host started after stop") {
            try await unstarted.start(listeners: try overrideListeners())
        }
    }
}
