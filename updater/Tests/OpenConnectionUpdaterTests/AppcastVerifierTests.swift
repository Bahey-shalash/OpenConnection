import CryptoKit
import Foundation
import Testing

@testable import OpenConnectionUpdater

/// What a feed must be to be believed: signed by the pinned key and not edited.
struct AppcastVerifierTests {
    private let key = Curve25519.Signing.PrivateKey()

    @Test("a feed signed by the pinned key verifies and decodes")
    func validSignatureRoundTrip() throws {
        let data = Fixture.feedData([Fixture.item()], key: key)
        let cast = try AppcastVerifier.verify(data, pinned: PinnedKey(key.publicKey))
        #expect(cast.items.count == 1)
        #expect(cast.items[0].version == Version("2.0"))
    }

    @Test("a feed signed by another key is rejected")
    func wrongKeyRejected() {
        let data = Fixture.feedData([Fixture.item()], key: key)
        let other = PinnedKey(Curve25519.Signing.PrivateKey().publicKey)
        #expect(throws: UpdateError.invalidFeedSignature) { try AppcastVerifier.verify(data, pinned: other) }
    }

    @Test("an edited payload is rejected")
    func tamperedPayloadRejected() throws {
        var env = try JSONDecoder().decode(SignedAppcast.self, from: Fixture.feedData([Fixture.item()], key: key))
        var payload = try #require(Data(base64Encoded: env.payload))
        let text = try #require(String(data: payload, encoding: .utf8)).replacingOccurrences(of: "OpenConnection-2.0.zip", with: "Evil-2.0.zip")
        payload = Data(text.utf8)
        env.payload = payload.base64EncodedString()
        let data = try JSONEncoder().encode(env)
        #expect(throws: UpdateError.invalidFeedSignature) { try AppcastVerifier.verify(data, pinned: PinnedKey(key.publicKey)) }
    }

    @Test("a garbage feed is rejected")
    func garbageFeedRejected() {
        #expect(throws: (any Error).self) { try AppcastVerifier.verify(Data("nope".utf8), pinned: PinnedKey(key.publicKey)) }
    }
}
