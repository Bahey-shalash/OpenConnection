import CryptoKit
import Foundation
import Testing

@testable import DaemonHost

/// Pins the byte output of the derived history key (invariants.md D05) for a fixed master key. A changed derivation makes the
/// retired history archive unreadable, so the expected values are constants, not recomputed.
struct HistoryKeyDerivationTests {
    /// The fixed master key: 0x00 through 0x1f.
    private let master = SymmetricKey(data: Data(0..<32))

    private func bytes(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { raw in raw.map { String(format: "%02x", $0) }.joined() }
    }

    /// Pins invariants.md D05: history key = HKDF-SHA256(master, salt "OpenConnection.HistoryKey.v1", info = keyIdentifier, 32 bytes).
    @Test("the history key of a fixed master key has the pinned bytes")
    func historyKeyHasThePinnedBytes() throws {
        let key = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        #expect(bytes(key) == "ab45bbb085bd1b7beea3811908dea6ead24ae94cc44e01708ec282a0025013fa")
        let other = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v2")
        #expect(bytes(other) == "0195c6869126eefb05d59d166e4aa09fcc830a4a5f7b829658ef113ab0cd9ca4")
    }

    /// Pins invariants.md D05: the derivation refuses a master key that is not 256 bits and an identifier outside the token rule.
    @Test("a short master key and a bad identifier are refused")
    func shortMasterKeyAndBadIdentifierAreRefused() {
        let short = SymmetricKey(data: Data(repeating: 1, count: 16))
        #expect(throws: (any Error).self) { try HistoryKeyDerivation.derive(master: short, keyIdentifier: "configuration-v1") }
        #expect(throws: (any Error).self) { try HistoryKeyDerivation.derive(master: master, keyIdentifier: "bad identifier") }
    }

    /// The same master and identifier give the same key; another identifier gives another; and the key is never the master itself.
    @Test("the history key is stable, differs per identifier and is not the master key")
    func historyKeyIsStableAndDomainSeparated() throws {
        let master = SymmetricKey(data: Data(repeating: 9, count: 32))
        let a = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let b = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v1")
        let c = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "v2")
        #expect(a.withUnsafeBytes { Data($0) } == b.withUnsafeBytes { Data($0) })
        #expect(a.withUnsafeBytes { Data($0) } != master.withUnsafeBytes { Data($0) })
        #expect(a.withUnsafeBytes { Data($0) } != c.withUnsafeBytes { Data($0) })
    }
}
