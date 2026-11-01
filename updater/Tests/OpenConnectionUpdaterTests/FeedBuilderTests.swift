import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// What `make-appcast` builds, and BUG-UPD-01: `make-appcast keygen` must never replace the release signing key.
struct FeedBuilderTests {
    private let key = Curve25519.Signing.PrivateKey()
    private let scratch = ScratchFolder("updater-feed")

    @Test("the builder hashes the archive")
    func feedBuilderHashesArchive() throws {
        let dir = try scratch.directory()
        try Data("hello".utf8).write(to: dir.appendingPathComponent("a.zip"))
        let input = FeedBuilder.Input(
            version: Version("1.1")!, build: 11, channel: .beta, minimumOS: Version("15.4")!,
            releaseNotesURL: URL(string: "https://x.example/n")!, downloadURL: URL(string: "https://x.example/a.zip")!,
            sha256: nil, size: nil, archive: "a.zip")
        let cast = try FeedBuilder.build(inputs: [input], relativeTo: dir, generatedAt: Date())
        #expect(cast.items[0].sha256 == Fixture.sha(Data("hello".utf8)))
        #expect(cast.items[0].size == 5)
    }

    @Test("a private key file with open permissions is refused")
    func privateKeyFilePermissionsEnforced() throws {
        let f = try scratch.directory().appendingPathComponent("k.key")
        try FeedBuilder.writePrivateKey(key, to: f)
        #expect(try FeedBuilder.loadPrivateKey(at: f).publicKey.rawRepresentation == key.publicKey.rawRepresentation)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.path)
        #expect(throws: (any Error).self) { try FeedBuilder.loadPrivateKey(at: f) }
    }

    @Test("keygen refuses an existing key file and leaves it unchanged")
    func keygenRefusesExistingKeyFileAndLeavesItUnchanged() throws {
        let f = try scratch.directory().appendingPathComponent("release.key")
        let original = Curve25519.Signing.PrivateKey()
        try FeedBuilder.writePrivateKey(original, to: f)
        let before = try Data(contentsOf: f)

        let error = #expect(throws: UpdateError.self) { try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f) }
        guard case .malformedFeed(let m) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(m.contains("already exists"), "\(m)")
        #expect(try Data(contentsOf: f) == before)
        #expect(try FeedBuilder.loadPrivateKey(at: f).publicKey.rawRepresentation == original.publicKey.rawRepresentation)
    }

    @Test("keygen refuses any existing file even if it is not a key")
    func keygenRefusesAnyExistingFileEvenIfNotAKey() throws {
        let f = try scratch.directory().appendingPathComponent("notes.txt")
        try Data("keep me".utf8).write(to: f)
        #expect(throws: (any Error).self) { try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f) }
        #expect(try Data(contentsOf: f) == Data("keep me".utf8))
    }

    @Test("keygen creates a new key owner-only")
    func keygenCreatesNewKeyOwnerOnly() throws {
        let f = try scratch.directory().appendingPathComponent("new.key")
        try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f)
        let mode = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
        #expect(mode.map { $0 & 0o777 } == 0o600)
    }
}
