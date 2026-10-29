import CryptoKit
import Foundation
import XCTest
import PolicyCore
@testable import DaemonHost

/// Pins the read-only Keychain lookups of the daemon's configuration key (invariants.md D04) with a fake backend. The live
/// Keychain item is checked in the VM, not here.
final class KeychainKeyLookupTests: XCTestCase {
    private final class RecordingBackend: KeychainReadBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [KeychainReadRequest] = []
        let size: Int
        init(size: Int = 32) { self.size = size }
        func read(_ request: KeychainReadRequest) throws -> Data {
            lock.lock()
            stored.append(request)
            lock.unlock()
            return Data(repeating: 7, count: size)
        }
        var requests: [KeychainReadRequest] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    /// Pins invariants.md D04: a key of any length other than 32 bytes is refused, not used.
    func testKeyMustBeExactly32Bytes() throws {
        for size in [31, 33] {
            let provider = try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: RecordingBackend(size: size))
            XCTAssertThrowsError(try provider.key(for: "configuration-v1")) { XCTAssertEqual($0 as? KeyProviderError, .invalidKeyLength) }
        }
    }

    /// Pins invariants.md D04: a rotation target is looked up as an account named like its identifier, and a configured identifier
    /// maps to its configured account. Every request keeps the product's one service and no interaction.
    func testRotationTargetIsLookedUpAsAnAccountNamedLikeItsIdentifier() throws {
        let backend = RecordingBackend()
        let provider = try RotatableKeychainKeyProvider(
            known: ["configuration-v1": "master-v1", "configuration-v2": "configuration-v2"], backend: backend)
        _ = try provider.key(for: "configuration-v1")
        _ = try provider.key(for: "configuration-v2")
        _ = try provider.key(for: "configuration-v3")
        let accounts = backend.requests.map(\.account)
        XCTAssertEqual(accounts, ["master-v1", "configuration-v2", "configuration-v3"])
        XCTAssertTrue(backend.requests.allSatisfy { $0.service == "local.openconnection.daemon.configuration" })
        XCTAssertTrue(backend.requests.allSatisfy { $0.denyInteraction && !$0.allowSynchronizable })
        XCTAssertThrowsError(try provider.key(for: "not a token"))
        XCTAssertThrowsError(try RotatableKeychainKeyProvider(known: [:], backend: backend))
        XCTAssertThrowsError(try RotatableKeychainKeyProvider(known: ["configuration-v1": "bad account"], backend: backend))
    }

    /// Pins invariants.md D04: a configuration sealed under another key identifier than the settings name stops the daemon at start.
    func testConfigurationKeyIdentifierMustMatchTheSettings() async throws {
        let folder = URL(fileURLWithPath: "/private/tmp/daemon-keyid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(folder)
        let configurationPath = folder.appendingPathComponent("configuration.enc").path
        let keys = try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: FixedKeychain())
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: configurationPath), keys: keys)
            .save(Configuration(policy: Policy(rules: [])), keyIdentifier: "configuration-v1", expectedRevision: nil)
        let mismatched = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.app", providerMachService: "local.openconnection.policy.provider",
            agentMachService: "local.openconnection.policy.agent", configurationPath: configurationPath,
            historyPath: folder.appendingPathComponent("history.enc").path, keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            configurationKeyIdentifier: "configuration-v2")
        do {
            _ = try await DaemonRuntime.prepare(settings: mismatched, keys: keys, environment: .testing())
            XCTFail("a stored configuration under another key identifier was accepted")
        } catch {
            XCTAssertEqual(error as? DaemonHostError, .invalidSettings("Configuration key identifier differs from explicit daemon settings"))
        }
    }
}
