import CryptoKit
import Testing

@testable import OpenConnectionUpdater

/// The pinned feed key is 32 raw bytes in base64.
struct PinnedKeyTests {
    @Test("a base64 public key is accepted and a short one refused")
    func pinnedKeyParsing() throws {
        let key = Curve25519.Signing.PrivateKey()
        _ = try PinnedKey(base64: key.publicKey.rawRepresentation.base64EncodedString())
        #expect(throws: (any Error).self) { try PinnedKey(base64: "AAAA") }
    }
}
