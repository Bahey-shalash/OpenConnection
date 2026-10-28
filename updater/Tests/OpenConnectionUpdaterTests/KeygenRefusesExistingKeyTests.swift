import XCTest
import CryptoKit
@testable import OpenConnectionUpdater

/// BUG-UPD-01: `make-appcast keygen` must never replace the release signing key.
final class KeygenRefusesExistingKeyTests: XCTestCase {
    func testKeygenRefusesExistingKeyFileAndLeavesItUnchanged() throws {
        let dir = Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("release.key")
        let original = Curve25519.Signing.PrivateKey()
        try FeedBuilder.writePrivateKey(original, to: f)
        let before = try Data(contentsOf: f)

        XCTAssertThrowsError(try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f)) { error in
            guard case .malformedFeed(let m) = error as? UpdateError else { return XCTFail("\(error)") }
            XCTAssertTrue(m.contains("already exists"), m)
        }
        XCTAssertEqual(try Data(contentsOf: f), before)
        XCTAssertEqual(try FeedBuilder.loadPrivateKey(at: f).publicKey.rawRepresentation, original.publicKey.rawRepresentation)
    }

    func testKeygenRefusesAnyExistingFileEvenIfNotAKey() throws {
        let dir = Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("notes.txt")
        try Data("keep me".utf8).write(to: f)
        XCTAssertThrowsError(try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f))
        XCTAssertEqual(try Data(contentsOf: f), Data("keep me".utf8))
    }

    func testKeygenCreatesNewKeyOwnerOnly() throws {
        let dir = Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("new.key")
        try FeedBuilder.writePrivateKey(Curve25519.Signing.PrivateKey(), to: f)
        let mode = try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode.map { $0 & 0o777 }, 0o600)
    }
}
