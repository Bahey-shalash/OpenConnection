import XCTest
import CryptoKit
@testable import OpenConnectionUpdater

final class FeedTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()

    func testValidSignatureRoundTrip() throws {
        let data = Fixture.feedData([Fixture.item()], key: key)
        let cast = try AppcastVerifier.verify(data, pinned: PinnedKey(key.publicKey))
        XCTAssertEqual(cast.items.count, 1)
        XCTAssertEqual(cast.items[0].version, Version("2.0"))
    }

    func testWrongKeyRejected() {
        let data = Fixture.feedData([Fixture.item()], key: key)
        let other = PinnedKey(Curve25519.Signing.PrivateKey().publicKey)
        XCTAssertThrowsError(try AppcastVerifier.verify(data, pinned: other)) { XCTAssertEqual($0 as? UpdateError, .invalidFeedSignature) }
    }

    func testTamperedPayloadRejected() throws {
        var env = try JSONDecoder().decode(SignedAppcast.self, from: Fixture.feedData([Fixture.item()], key: key))
        var payload = Data(base64Encoded: env.payload)!
        let text = String(data: payload, encoding: .utf8)!.replacingOccurrences(of: "OpenConnection-2.0.zip", with: "Evil-2.0.zip")
        payload = Data(text.utf8); env.payload = payload.base64EncodedString()
        let data = try JSONEncoder().encode(env)
        XCTAssertThrowsError(try AppcastVerifier.verify(data, pinned: PinnedKey(key.publicKey))) { XCTAssertEqual($0 as? UpdateError, .invalidFeedSignature) }
    }

    func testGarbageFeedRejected() {
        XCTAssertThrowsError(try AppcastVerifier.verify(Data("nope".utf8), pinned: PinnedKey(key.publicKey)))
    }

    func testSigningRefusesHTTPDownloadURL() {
        var item = Fixture.item(); item.downloadURL = URL(string: "http://updates.example.org/x.zip")!
        XCTAssertThrowsError(try AppcastSigner.sign(Appcast(generatedAt: Date(), items: [item]), with: key))
    }

    func testVersionOrdering() {
        XCTAssertLessThan(Version("1.9")!, Version("1.10")!)
        XCTAssertLessThan(Version("2.0-beta.1")!, Version("2.0")!)
        XCTAssertEqual(Version("2.0.0"), Version("2"))
        XCTAssertNil(Version("1.x"))
    }

    func testPinnedKeyParsing() throws {
        _ = try PinnedKey(base64: key.publicKey.rawRepresentation.base64EncodedString())
        XCTAssertThrowsError(try PinnedKey(base64: "AAAA"))
    }

    func testFeedBuilderHashesArchive() throws {
        let dir = Fixture.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try Data("hello".utf8).write(to: dir.appendingPathComponent("a.zip"))
        let input = FeedBuilder.Input(version: Version("1.1")!, build: 11, channel: .beta, minimumOS: Version("15.4")!,
                                      releaseNotesURL: URL(string: "https://x.example/n")!, downloadURL: URL(string: "https://x.example/a.zip")!,
                                      sha256: nil, size: nil, archive: "a.zip")
        let cast = try FeedBuilder.build(inputs: [input], relativeTo: dir, generatedAt: Date())
        XCTAssertEqual(cast.items[0].sha256, Fixture.sha(Data("hello".utf8)))
        XCTAssertEqual(cast.items[0].size, 5)
    }

    func testPrivateKeyFilePermissionsEnforced() throws {
        let dir = Fixture.tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("k.key")
        try FeedBuilder.writePrivateKey(key, to: f)
        XCTAssertEqual(try FeedBuilder.loadPrivateKey(at: f).publicKey.rawRepresentation, key.publicKey.rawRepresentation)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.path)
        XCTAssertThrowsError(try FeedBuilder.loadPrivateKey(at: f))
    }
}
