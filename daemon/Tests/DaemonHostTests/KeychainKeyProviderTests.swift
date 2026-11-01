import CryptoKit
import Foundation
import Testing

@testable import DaemonHost

/// Pins the read-only Keychain lookups of the daemon's configuration key (invariants.md D04) with a fake backend. The live
/// Keychain item is checked in the VM, not here.
struct KeychainKeyProviderTests {
    /// Pins invariants.md D04: the one service, the configured account, no interaction and no synchronisation; any other
    /// identifier, a foreign account name, a denied read and a key of 31 bytes are all refused (fail closed).
    @Test("a key is read from the one service with no interaction and anything else is refused")
    func keyIsReadFromTheOneServiceAndAnythingElseIsRefused() throws {
        let backend = RecordingKeychain()
        let provider = try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: backend)
        #expect(try provider.key(for: "configuration-v1").bitCount == 256)
        #expect(backend.requests.count == 1)
        #expect(backend.requests.first?.service == "local.openconnection.daemon.configuration")
        #expect(backend.requests.first?.account == "master-v1")
        #expect(backend.requests.first?.denyInteraction == true)
        #expect(backend.requests.first?.allowSynchronizable == false)
        #expect(throws: (any Error).self) { try provider.key(for: "other-product-secret") }
        #expect(backend.requests.count == 1)
        #expect(throws: (any Error).self) { try KeychainKeyProvider(account: "credential/other", keyIdentifier: "v1", backend: backend) }
        let denied = try KeychainKeyProvider(account: "v1", keyIdentifier: "v1", backend: RecordingKeychain(failure: .accessDenied))
        #expect(throws: KeyProviderError.accessDenied) { try denied.key(for: "v1") }
        let short = try KeychainKeyProvider(account: "v1", keyIdentifier: "v1", backend: RecordingKeychain(bytes: Data(repeating: 0, count: 31)))
        #expect(throws: (any Error).self) { try short.key(for: "v1") }
    }

    /// Pins invariants.md D04: a key of any length other than 32 bytes is refused, not used.
    @Test("a key that is not exactly 32 bytes is refused", arguments: [31, 33])
    func keyThatIsNotExactly32BytesIsRefused(size: Int) throws {
        let backend = RecordingKeychain(bytes: Data(repeating: 7, count: size))
        let provider = try KeychainKeyProvider(account: "master-v1", keyIdentifier: "configuration-v1", backend: backend)
        #expect(throws: KeyProviderError.invalidKeyLength) { try provider.key(for: "configuration-v1") }
    }

    /// Pins invariants.md D04: a rotation target is looked up as an account named like its identifier, and a configured identifier
    /// maps to its configured account. Every request keeps the product's one service and no interaction.
    @Test("a rotation target is looked up as an account named like its identifier")
    func rotationTargetIsLookedUpAsAnAccountNamedLikeItsIdentifier() throws {
        let backend = RecordingKeychain()
        let provider = try RotatableKeychainKeyProvider(
            known: ["configuration-v1": "master-v1", "configuration-v2": "configuration-v2"], backend: backend)
        _ = try provider.key(for: "configuration-v1")
        _ = try provider.key(for: "configuration-v2")
        _ = try provider.key(for: "configuration-v3")
        let accounts = backend.requests.map(\.account)
        #expect(accounts == ["master-v1", "configuration-v2", "configuration-v3"])
        #expect(backend.requests.allSatisfy { $0.service == "local.openconnection.daemon.configuration" })
        #expect(backend.requests.allSatisfy { $0.denyInteraction && !$0.allowSynchronizable })
        #expect(throws: (any Error).self) { try provider.key(for: "not a token") }
        #expect(throws: (any Error).self) { try RotatableKeychainKeyProvider(known: [:], backend: backend) }
        #expect(throws: (any Error).self) { try RotatableKeychainKeyProvider(known: ["configuration-v1": "bad account"], backend: backend) }
    }
}
