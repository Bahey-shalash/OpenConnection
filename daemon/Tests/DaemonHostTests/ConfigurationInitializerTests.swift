import CryptoKit
import Foundation
import XCTest
import FileSystemPort
@testable import DaemonHost
import PolicyCore
import TrafficStats

final class ConfigurationInitializerTests: XCTestCase {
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
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-init-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(url)
        return url
    }

    func testWritesAnEmptySilentAllowConfigurationOnceThatTheHostCanOpen() async throws {
        let dir = try folder()
        let opts = try settings(dir)
        let keys = try KeychainKeyProvider(account: opts.keychainAccount, keyIdentifier: opts.keyIdentifier, backend: FixedKeychain())
        let revision = try await ConfigurationInitializer.initialize(settings: opts, keys: keys, fileSystem: LiveFileSystem())
        XCTAssertEqual(revision, 1)
        let stored = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: opts.configurationPath), keys: keys).load()
        let configuration = try XCTUnwrap(stored).configuration
        XCTAssertTrue(configuration.policy.rules.isEmpty)
        XCTAssertEqual(configuration.policy.mode, .silentAllow, "a fresh install must not make flows wait for prompts")
        XCTAssertEqual(configuration.policy.filterEnabled, true)
        XCTAssertEqual(stored?.keyIdentifier, opts.keyIdentifier)
        // A second run never replaces it.
        do {
            try await ConfigurationInitializer.initialize(settings: opts, keys: keys, fileSystem: LiveFileSystem())
            XCTFail("replaced an existing configuration")
        } catch { XCTAssertEqual(error as? ConfigurationInitializer.InitializationError, .configurationExists) }
        // The host starts from it.
        var environment = HostEnvironment.testing()
        environment.generationCounter = InMemoryGenerationCounter()
        let runtime = try await DaemonRuntime.prepare(settings: opts, keys: keys, environment: environment)
        _ = runtime
    }

    func testFailsWithoutTheProvisionedKeyAndWritesNothing() async throws {
        let dir = try folder()
        let opts = try settings(dir)
        struct NoKeys: ConfigurationKeyProvider { func key(for identifier: String) throws -> SymmetricKey { throw KeyProviderError.invalidIdentifier } }
        do {
            try await ConfigurationInitializer.initialize(settings: opts, keys: NoKeys(), fileSystem: LiveFileSystem())
            XCTFail("wrote without a key")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: opts.configurationPath))
    }
}
