import CryptoKit
import Foundation
import Testing

@testable import DaemonHost

/// Pins the byte output of the derived statistics key (invariants.md D05) for a fixed master key. A changed derivation makes the
/// statistics unreadable, so the expected values are constants, not recomputed.
struct TrafficKeyDerivationTests {
    /// The fixed master key: 0x00 through 0x1f.
    private let master = SymmetricKey(data: Data(0..<32))

    private func bytes(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { raw in raw.map { String(format: "%02x", $0) }.joined() }
    }

    /// Pins invariants.md D05: statistics key = HKDF-SHA256(master, salt "OpenConnection.TrafficKey.v1", info = keyIdentifier, 32 bytes).
    @Test("the statistics key of a fixed master key has the pinned bytes")
    func statisticsKeyHasThePinnedBytes() throws {
        let key = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        #expect(bytes(key) == "7df227749b6678ed814944a5340e611b7388cd55c3c60970f3648716abf362e1")
    }

    /// Pins invariants.md D05: the two derivations differ only in their salt, so they never share a key.
    @Test("the history and statistics keys are domain separated")
    func historyAndStatisticsKeysAreDomainSeparated() throws {
        let history = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        let traffic = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        #expect(bytes(history) != bytes(traffic))
    }

    /// Pins invariants.md D05: the derivation refuses a master key that is not 256 bits and an identifier outside the token rule.
    @Test("a short master key and an empty identifier are refused")
    func shortMasterKeyAndEmptyIdentifierAreRefused() {
        let short = SymmetricKey(data: Data(repeating: 1, count: 16))
        #expect(throws: (any Error).self) { try TrafficKeyDerivation.derive(master: short, keyIdentifier: "configuration-v1") }
        #expect(throws: (any Error).self) { try TrafficKeyDerivation.derive(master: master, keyIdentifier: "") }
    }

    /// The statistics key is neither the history key, nor the master key, and the same inputs give the same key again.
    @Test("the statistics key differs from the history and master keys and is stable")
    func statisticsKeyIsSeparateFromHistoryAndMasterKeys() throws {
        let master = SymmetricKey(data: Data(repeating: 9, count: 32))
        let traffic = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let history = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }
        #expect(bytes(traffic) != bytes(history))
        #expect(bytes(traffic) != bytes(master))
        #expect(try bytes(traffic) == bytes(TrafficKeyDerivation.derive(master: master, keyIdentifier: "v1")))
    }
}
