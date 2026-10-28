import CryptoKit
import Foundation
import XCTest
@testable import PolicyCore

/// The encrypted configuration file (`configuration.enc`) as an installed system holds it: a golden envelope sealed once by
/// `EncryptedConfigurationStore.save` under a fixed test key and committed. Every later build must open it. AES-GCM uses a
/// random nonce, so the envelope is checked by opening it, not by re-sealing and comparing bytes.
final class ConfigurationEnvelopeGoldenTests: XCTestCase {
    private struct FixedKeys: ConfigurationKeyProvider {
        let byte: UInt8
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: byte, count: 32)) }
    }
    private static let topic = "ConfigurationEnvelope"
    private static let name = "configuration-v1.enc"
    private static let keyIdentifier = "configuration-v1"
    private static let keys = FixedKeys(byte: 0x01)

    /// A fresh folder for this test, removed when it ends.
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("envelope-golden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The golden bytes. Record mode seals the golden configuration twice (revision 2), as the daemon would after one edit.
    private func golden() async throws -> Data {
        var recorded: Data?
        if GoldenFile.isRecording {
            let url = try temporaryDirectory().appendingPathComponent("record.enc")
            let store = EncryptedConfigurationStore(url: url, keys: Self.keys)
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: nil)
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 1)
            recorded = try Data(contentsOf: url)
        }
        return try GoldenFile.read(Self.topic, Self.name) { try XCTUnwrap(recorded) }
    }
    /// A working copy of the golden, so a test that saves never touches the committed file.
    private func copy(_ data: Data) throws -> URL {
        let url = try temporaryDirectory().appendingPathComponent("configuration.enc")
        try data.write(to: url)
        return url
    }
    private func envelope(_ data: Data) throws -> [String: Any] { try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private static func authenticatedData(_ envelope: [String: Any]) -> Data {
        let fields = [envelope["format"], envelope["version"], envelope["keyIdentifier"], envelope["revision"]].map { "\($0 ?? "")" }
        return Data(fields.joined(separator: "\u{0}").utf8)
    }
    private func assertLoadFails(_ data: Data, keys: FixedKeys = FixedKeys(byte: 0x01), _ message: String, file: StaticString = #filePath, line: UInt = #line)
        async throws
    {
        let store = EncryptedConfigurationStore(url: try copy(data), keys: keys)
        do {
            _ = try await store.load()
            XCTFail(message, file: file, line: line)
        } catch {}
    }

    /// Pins invariants.md D01 (a file written by an earlier build opens, with its revision and key identifier) and D09 inside it.
    func testGoldenEnvelopeOpensUnderTheFixedKey() async throws {
        let store = EncryptedConfigurationStore(url: try copy(try await golden()), keys: Self.keys)
        let loaded = try await store.load()
        let stored = try XCTUnwrap(loaded)
        XCTAssertEqual(stored.revision, 2)
        XCTAssertEqual(stored.keyIdentifier, Self.keyIdentifier)
        XCTAssertEqual(try GoldenFile.json(stored.configuration), try GoldenFile.json(GoldenConfiguration.make()))
    }

    /// Pins invariants.md D01: envelope keys and values, the authenticated data and the plaintext encoding (sorted keys, ISO 8601).
    func testEnvelopeLayoutAuthenticatedDataAndPlaintextEncoding() async throws {
        let data = try await golden()
        let fields = try envelope(data)
        XCTAssertEqual(Set(fields.keys), ["format", "version", "keyIdentifier", "revision", "sealedData"])
        XCTAssertEqual(fields["format"] as? String, "OpenConnection.Configuration")
        XCTAssertEqual(fields["version"] as? Int, 1)
        XCTAssertEqual(fields["keyIdentifier"] as? String, Self.keyIdentifier)
        XCTAssertEqual(fields["revision"] as? Int, 2)
        // The envelope itself is compact JSON with sorted keys and the box as base64.
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix(#"{"format":"OpenConnection.Configuration","keyIdentifier":"configuration-v1","revision":2,"sealedData":""#), text)
        XCTAssertTrue(text.hasSuffix(#"","version":1}"#), text)

        let combined = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fields["sealedData"] as? String)))
        let box = try AES.GCM.SealedBox(combined: combined)
        let key = try Self.keys.key(for: Self.keyIdentifier)
        XCTAssertEqual(Self.authenticatedData(fields), Data("OpenConnection.Configuration\u{0}1\u{0}configuration-v1\u{0}2".utf8))
        let plaintext = try AES.GCM.open(box, using: key, authenticating: Self.authenticatedData(fields))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        XCTAssertEqual(plaintext, try encoder.encode(GoldenConfiguration.make()), "the plaintext is the configuration with sorted keys and ISO 8601 dates")
        XCTAssertFalse(text.contains("example.com"), "only ciphertext is on disk")
    }

    /// Pins invariants.md D01: a changed header field, another key, another version or a damaged box is refused.
    func testTamperedHeaderWrongKeyAndUnknownVersionAreRefused() async throws {
        let data = try await golden()
        for (field, value) in [("revision", 3 as Any), ("keyIdentifier", "configuration-v2"), ("format", "OpenConnection.Settings")] {
            var fields = try envelope(data)
            fields[field] = value
            try await assertLoadFails(try JSONSerialization.data(withJSONObject: fields), "changed \(field) must fail authentication")
        }
        try await assertLoadFails(data, keys: FixedKeys(byte: 0x02), "another key must fail authentication")
        var damaged = try envelope(data)
        var box = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(damaged["sealedData"] as? String)))
        box[box.count / 2] ^= 0x01
        damaged["sealedData"] = box.base64EncodedString()
        try await assertLoadFails(try JSONSerialization.data(withJSONObject: damaged), "a damaged box must fail authentication")

        var future = try envelope(data)
        future["version"] = 2
        let store = EncryptedConfigurationStore(url: try copy(try JSONSerialization.data(withJSONObject: future)), keys: Self.keys)
        do {
            _ = try await store.load()
            XCTFail("version 2 must be refused")
        } catch ConfigurationStoreError.unsupportedVersion(let version) { XCTAssertEqual(version, 2) }
    }

    /// Pins invariants.md D01: the next save over the golden file needs its revision and writes revision 3; a stale one is refused.
    func testSavingOverTheGoldenContinuesItsRevision() async throws {
        let url = try copy(try await golden())
        let store = EncryptedConfigurationStore(url: url, keys: Self.keys)
        do {
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 1)
            XCTFail("a stale revision must be refused")
        } catch ConfigurationStoreError.revisionConflict(let expected, let actual) {
            XCTAssertEqual(expected, 1)
            XCTAssertEqual(actual, 2)
        }
        let revision = try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 2)
        XCTAssertEqual(revision, 3)
        let reloaded = try await store.load()
        XCTAssertEqual(reloaded?.revision, 3)
        XCTAssertEqual(try envelope(try Data(contentsOf: url))["revision"] as? Int, 3)
    }
}
