import CryptoKit
import XCTest

@testable import OpenConnectionUpdater

/// Golden signed feed made with a fixed Ed25519 seed (32 bytes of 0x01): a feed signed by one build must verify in another.
final class SignedAppcastGoldenTests: XCTestCase {
    private let topic = "SignedAppcast"
    private let fileName = "appcast.json"
    private let key = try! Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x01, count: 32))

    private var appcast: Appcast {
        Appcast(
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            items: [
                AppcastItem(
                    version: Version("2.1")!, build: 21, channel: .stable, minimumOS: Version("15.4")!,
                    releaseNotesURL: URL(string: "https://updates.example.org/notes/2.1.html")!,
                    downloadURL: URL(string: "https://updates.example.org/OpenConnection-2.1.zip")!,
                    sha256: String(repeating: "ab", count: 32), size: 1_234_567),
                AppcastItem(
                    version: Version("2.2-beta.1")!, build: 22, channel: .beta, minimumOS: Version("15.4")!,
                    releaseNotesURL: URL(string: "https://updates.example.org/notes/2.2-beta.1.html")!,
                    downloadURL: URL(string: "https://updates.example.org/OpenConnection-2.2-beta.1.zip")!,
                    sha256: String(repeating: "cd", count: 32), size: 7_654_321)
            ])
    }

    /// Pins invariants.md D50: the signed payload bytes of the fixed feed are the committed ones (sorted keys, no escaped slashes, ISO 8601).
    func testPayloadBytesMatchTheCommittedFile() throws {
        let signed = try AppcastSigner.sign(appcast, with: key)
        try GoldenFile.record(try AppcastSigner.encode(signed), topic, fileName)
        let committed = try JSONDecoder().decode(SignedAppcast.self, from: try GoldenFile.read(topic, fileName))
        XCTAssertEqual(committed.payload, signed.payload)
        let text = String(decoding: try XCTUnwrap(Data(base64Encoded: committed.payload)), as: UTF8.self)
        let prefix = "{\"generatedAt\":\"2027-01-15T08:00:00Z\",\"items\":[{\"build\":21,\"channel\":\"stable\",\"downloadURL\":\"https://"
        XCTAssertTrue(text.hasPrefix(prefix), text)
        XCTAssertTrue(text.hasSuffix("\"schema\":1}"), text)
    }

    /// Pins invariants.md D50: the committed feed verifies with the pinned key and decodes to the expected items.
    func testCommittedFeedVerifiesAndDecodes() throws {
        let cast = try AppcastVerifier.verify(try GoldenFile.read(topic, fileName), pinned: PinnedKey(key.publicKey))
        XCTAssertEqual(cast, appcast)
        XCTAssertEqual(cast.schema, 1)
        XCTAssertEqual(cast.items[1].channel, .beta)
    }

    /// Pins invariants.md D50: envelope keys, item keys and base64 text.
    func testEnvelopeAndItemKeys() throws {
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: try GoldenFile.read(topic, fileName)) as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["payload", "signature"])
        let payload = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(envelope["payload"] as? String)))
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(envelope["signature"] as? String))?.count, 64)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schema", "generatedAt", "items"])
        let item = try XCTUnwrap((object["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(
            Set(item.keys), ["version", "build", "channel", "minimumOS", "releaseNotesURL", "downloadURL", "sha256", "size"])
        XCTAssertEqual(item["version"] as? String, "2.1")
        XCTAssertEqual(item["build"] as? Int, 21)
    }

    /// Pins invariants.md D50: a signature from another key or an edited payload is refused.
    func testOtherKeyAndEditedPayloadAreRefused() throws {
        let data = try GoldenFile.read(topic, fileName)
        XCTAssertThrowsError(try AppcastVerifier.verify(data, pinned: PinnedKey(Curve25519.Signing.PrivateKey().publicKey))) {
            XCTAssertEqual($0 as? UpdateError, .invalidFeedSignature)
        }
        var envelope = try JSONDecoder().decode(SignedAppcast.self, from: data)
        let edited = String(decoding: try XCTUnwrap(Data(base64Encoded: envelope.payload)), as: UTF8.self).replacingOccurrences(of: "1234567", with: "1234568")
        envelope.payload = Data(edited.utf8).base64EncodedString()
        XCTAssertThrowsError(try AppcastVerifier.verify(try JSONEncoder().encode(envelope), pinned: PinnedKey(key.publicKey))) {
            XCTAssertEqual($0 as? UpdateError, .invalidFeedSignature)
        }
    }
}
