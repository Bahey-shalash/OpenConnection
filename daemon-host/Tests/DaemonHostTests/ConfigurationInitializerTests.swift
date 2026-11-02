import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import SharedTestSupport
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

struct ConfigurationInitializerTests {
    private let scratch = ScratchFolder("daemon-init")

    private func settings(_ folder: URL) throws -> DaemonSettings {
        let json: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": folder.appendingPathComponent("configuration.enc").path, "historyPath": folder.appendingPathComponent("history.enc").path,
            "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("an empty Silent Allow configuration is written once and the host can open it")
    func emptySilentAllowConfigurationIsWrittenOnceAndTheHostCanOpenIt() async throws {
        let opts = try settings(try scratch.privateDirectory())
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: FixedKeychain())
        let revision = try await ConfigurationInitializer.initialize(settings: opts, keys: keys, fileSystem: LiveFileSystem())
        #expect(revision == 1)
        let stored = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys).load()
        let configuration = try #require(stored).configuration
        #expect(configuration.policy.rules.isEmpty)
        #expect(configuration.policy.mode == .silentAllow, "a fresh install must not make flows wait for prompts")
        #expect(configuration.policy.filterEnabled == true)
        #expect(stored?.keyIdentifier == opts.keyIdentifier)
        // A second run never replaces it.
        await #expect(throws: ConfigurationInitializer.InitializationError.configurationExists, "replaced an existing configuration") {
            try await ConfigurationInitializer.initialize(settings: opts, keys: keys, fileSystem: LiveFileSystem())
        }
        // The host starts from it.
        var environment = HostEnvironment.testing()
        environment.generationCounter = InMemoryGenerationCounter()
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: environment)
        _ = runtime
    }

    @Test("without the provisioned key nothing is written")
    func withoutTheProvisionedKeyNothingIsWritten() async throws {
        let opts = try settings(try scratch.privateDirectory())
        struct NoKeys: ConfigurationKeyProvider { func key(for identifier: String) throws -> SymmetricKey { throw KeyProviderError.invalidIdentifier } }
        await #expect(throws: (any Error).self, "wrote without a key") {
            try await ConfigurationInitializer.initialize(settings: opts, keys: NoKeys(), fileSystem: LiveFileSystem())
        }
        #expect(!FileManager.default.fileExists(atPath: opts.configurationPath))
    }
}
