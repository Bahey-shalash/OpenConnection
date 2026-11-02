import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// Golden signed feed made with a fixed Ed25519 seed (32 bytes of 0x01): a feed signed by one build must verify in another.
struct SignedAppcastGoldenTests {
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

    private func read(filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        try GoldenFile.read(topic, fileName, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md D50: the signed payload bytes of the fixed feed are the committed ones (sorted keys, no escaped slashes, ISO 8601).
    @Test("the signed payload bytes match the committed file")
    func payloadBytesMatchTheCommittedFile() throws {
        let signed = try AppcastSigner.sign(appcast, with: key)
        try GoldenFile.record(try AppcastSigner.encode(signed), topic, fileName)
        let committed = try JSONDecoder().decode(SignedAppcast.self, from: try read())
        #expect(committed.payload == signed.payload)
        let text = String(decoding: try #require(Data(base64Encoded: committed.payload)), as: UTF8.self)
        let prefix = "{\"generatedAt\":\"2027-01-15T08:00:00Z\",\"items\":[{\"build\":21,\"channel\":\"stable\",\"downloadURL\":\"https://"
        #expect(text.hasPrefix(prefix), "\(text)")
        #expect(text.hasSuffix("\"schema\":1}"), "\(text)")
    }

    /// Pins invariants.md D50: the committed feed verifies with the pinned key and decodes to the expected items.
    @Test("the committed feed verifies and decodes")
    func committedFeedVerifiesAndDecodes() throws {
        let cast = try AppcastVerifier.verify(try read(), pinned: PinnedKey(key.publicKey))
        #expect(cast == appcast)
        #expect(cast.schema == 1)
        #expect(cast.items[1].channel == .beta)
    }

    /// Pins invariants.md D50: envelope keys, item keys and base64 text.
    @Test("the envelope and item keys are as committed")
    func envelopeAndItemKeys() throws {
        let envelope = try #require(JSONSerialization.jsonObject(with: try read()) as? [String: Any])
        #expect(Set(envelope.keys) == ["payload", "signature"])
        let payloadText = try #require(envelope["payload"] as? String)
        let payload = try #require(Data(base64Encoded: payloadText))
        let signatureText = try #require(envelope["signature"] as? String)
        #expect(Data(base64Encoded: signatureText)?.count == 64)
        let object = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Set(object.keys) == ["schema", "generatedAt", "items"])
        let item = try #require((object["items"] as? [[String: Any]])?.first)
        #expect(Set(item.keys) == ["version", "build", "channel", "minimumOS", "releaseNotesURL", "downloadURL", "sha256", "size"])
        #expect(item["version"] as? String == "2.1")
        #expect(item["build"] as? Int == 21)
    }

    /// Pins invariants.md D50: a signature from another key or an edited payload is refused.
    @Test("another key and an edited payload are refused")
    func otherKeyAndEditedPayloadAreRefused() throws {
        let data = try read()
        #expect(throws: UpdateError.invalidFeedSignature) {
            try AppcastVerifier.verify(data, pinned: PinnedKey(Curve25519.Signing.PrivateKey().publicKey))
        }
        var envelope = try JSONDecoder().decode(SignedAppcast.self, from: data)
        let edited = String(decoding: try #require(Data(base64Encoded: envelope.payload)), as: UTF8.self).replacingOccurrences(of: "1234567", with: "1234568")
        envelope.payload = Data(edited.utf8).base64EncodedString()
        let tampered = try JSONEncoder().encode(envelope)
        #expect(throws: UpdateError.invalidFeedSignature) { try AppcastVerifier.verify(tampered, pinned: PinnedKey(key.publicKey)) }
    }
}
