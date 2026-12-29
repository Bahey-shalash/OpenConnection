import CryptoKit
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// What `DaemonRuntime.prepare` builds and refuses before any listener exists: which optional services exist for which switches, what
/// it refuses before it builds anything, and the profile projection. Start, stop and the running host are in
/// `DaemonRuntimeIntegrationTests`, which needs real XPC.
struct DaemonRuntimeTests {
    private let scratch = ScratchFolder("daemon-runtime")

    private func settings(
        _ folder: URL, profile: String? = nil, subscriptions: Bool? = nil, discovery: Bool? = nil, geo: Bool? = nil, geoUpdates: Bool? = nil,
        keyIdentifier: String? = nil
    ) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.provider", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.agent", providerMachService: "local.openconnection.provider",
            agentMachService: "local.openconnection.agent", configurationPath: folder.appendingPathComponent("configuration.enc").path,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            activeProfileID: profile, subscriptionsEnabled: subscriptions, networkDiscoveryEnabled: discovery, configurationKeyIdentifier: keyIdentifier,
            geoEnabled: geo, geoUpdatesEnabled: geoUpdates)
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

    @Test("the profile projection is explicit and does not change the stored configuration")
    func profileProjectionIsExplicitAndDoesNotChangeTheStoredConfiguration() throws {
        var work = Rule(id: "work-rule", action: .deny)
        work.profileID = "work"
        var home = Rule(id: "home-rule", action: .allow)
        home.profileID = "home"
        let config = Configuration(
            policy: Policy(rules: [Rule(id: "global", action: .ask), work, home]),
            profiles: [Profile(id: "work", name: "Work", mode: .silentDeny), Profile(id: "home", name: "Home")])
        let selected = try DaemonRuntime.effectivePolicy(configuration: config, activeProfileID: "work")
        #expect(selected.rules.map(\.id) == ["global", "work-rule"])
        #expect(selected.rules.allSatisfy { $0.profileID == nil })
        #expect(selected.mode == .silentDeny)
        #expect(config.policy.rules[1].profileID == "work")
        #expect(throws: (any Error).self) { try DaemonRuntime.effectivePolicy(configuration: config, activeProfileID: "unknown") }
    }

    /// The history is journaled as it is recorded (behaviour change 7): flushing writes what is queued and no archive is saved any more.
    @Test("an encrypted configuration is prepared and restored without listeners")
    func encryptedConfigurationIsPreparedAndRestoredWithoutListeners() async throws {
        let opts = settings(try scratch.privateDirectory())
        let configuration = Configuration(policy: Policy(rules: []))
        let backend = RecordingKeychain()
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: backend)
        let store = EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys)
        _ = try await store.save(configuration, keyIdentifier: opts.keyIdentifier, expectedRevision: nil)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: .testing())
        let status = await runtime.status()
        #expect(!status.listenersActive)
        #expect(status.configurationRevision == 1)
        try await runtime.flushHistory()
        #expect(!FileManager.default.fileExists(atPath: opts.historyPath), "the retired archive is never written")
        let restored = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: .testing())
        let restoredStatus = await restored.status()
        #expect(!restoredStatus.listenersActive)
        #expect(restoredStatus.statistics.state == .ok)
        try await runtime.stop()
        try await restored.stop()
        await #expect(throws: DaemonHostError.lifecycle("Daemon stopped"), "a stopped host flushed") { try await runtime.flushHistory() }
    }

    /// Pins invariants.md D04: a configuration sealed under a key the Keychain does not have stops the daemon at start, and stays as it is.
    @Test("a configuration under a key that is not there stops the host")
    func aConfigurationUnderAKeyThatIsNotThereStopsTheHost() async throws {
        struct Other: ConfigurationKeyProvider { func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(size: .bits256) } }
        let opts = settings(try scratch.privateDirectory())
        let url = URL(fileURLWithPath: opts.configurationPath)
        _ = try await EncryptedConfigurationStore(url: url, keys: Other())
            .save(Configuration(policy: Policy(rules: [])), keyIdentifier: "configuration-v2", expectedRevision: nil)
        let before = try Data(contentsOf: url)
        await #expect(throws: KeyProviderError.invalidIdentifier) {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: try keys(opts), environment: .testing())
        }
        #expect(try Data(contentsOf: url) == before)
    }

    /// With the switches off, none of the optional services is built; geolocation updates stay off while locations are on, by default.
    @Test("switched-off services are not built and geolocation updates are off by default")
    func switchedOffServicesAreNotBuiltAndGeolocationUpdatesAreOffByDefault() async throws {
        let folder = try scratch.privateDirectory()
        let off = settings(folder, subscriptions: false, discovery: false, geo: false)
        let provider = try keys(off)
        try await store(off, keys: provider)
        let none = try await DaemonRuntime.prepare(settings: off, keys: provider, environment: environment())
        #expect(none.subscriptions == nil)
        #expect(none.subscriptionManager == nil)
        #expect(none.subscriptionUpdater == nil)
        #expect(none.discovery == nil)
        #expect(none.geo == nil)
        #expect(none.geoStore == nil)
        #expect(none.geoUpdates == nil)
        let defaults = try await DaemonRuntime.prepare(settings: settings(folder), keys: provider, environment: environment())
        #expect(defaults.subscriptions != nil)
        #expect(defaults.discovery != nil)
        #expect(defaults.geoStore != nil)
        #expect(defaults.geoUpdates == nil, "updates are off unless geoUpdatesEnabled is set")
    }

    /// `prepare` refuses a settings file whose configuration does not exist, and a profile the configuration does not have.
    @Test("a missing configuration and an unknown profile are refused")
    func missingConfigurationAndUnknownProfileAreRefused() async throws {
        let folder = try scratch.privateDirectory()
        let opts = settings(folder)
        let provider = try keys(opts)
        await #expect(throws: DaemonHostError.configurationMissing, "a missing configuration was accepted") {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        }
        try await store(opts, keys: provider)
        await #expect(throws: (any Error).self, "an unknown active profile was accepted") {
            _ = try await DaemonRuntime.prepare(settings: settings(folder, profile: "unknown"), keys: provider, environment: environment())
        }
        _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
    }

    /// `prepare` refuses settings that fail validation before it reads any storage, and storage that group or others can write.
    @Test("invalid settings and unsafe storage are refused")
    func invalidSettingsAndUnsafeStorageAreRefused() async throws {
        let folder = try scratch.privateDirectory()
        let opts = settings(folder)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let invalid = settings(folder, profile: nil)
        let broken = DaemonSettings(
            providerTeam: "*", providerBundleIdentifier: invalid.providerBundleIdentifier, agentTeam: invalid.agentTeam,
            agentBundleIdentifier: invalid.agentBundleIdentifier, providerMachService: invalid.providerMachService,
            agentMachService: invalid.agentMachService, configurationPath: invalid.configurationPath, historyPath: invalid.historyPath,
            keychainAccount: invalid.keychainAccount, keyIdentifier: invalid.keyIdentifier)
        await #expect(throws: (any Error).self, "invalid settings were accepted") {
            _ = try await DaemonRuntime.prepare(settings: broken, keys: provider, environment: environment())
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: opts.configurationPath)
        let refusal = await #expect(throws: DaemonHostError.self, "a world-writable configuration was accepted") {
            _ = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        }
        guard case .unsafePath? = refusal else {
            Issue.record("\(String(describing: refusal))")
            return
        }
    }

    /// Behaviour change 9: an archive of the retired history that cannot be read no longer stops the host. It is left untouched and
    /// not imported, and the host prepares and runs.
    @Test("an unreadable history archive is left in place and the host runs")
    func unreadableHistoryArchiveIsLeftInPlaceAndTheHostRuns() async throws {
        let folder = try scratch.privateDirectory()
        let opts = settings(folder)
        let provider = try keys(opts)
        try await store(opts, keys: provider)
        let damaged = Data("not an archive".utf8)
        try damaged.write(to: URL(fileURLWithPath: opts.historyPath))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: opts.historyPath)
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: provider, environment: environment())
        let status = await runtime.status()
        #expect(status.statistics.state == .ok)
        #expect(try Data(contentsOf: URL(fileURLWithPath: opts.historyPath)) == damaged)
        try await runtime.stop()
    }
}
