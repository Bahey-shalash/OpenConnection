import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// The encrypted configuration file (`configuration.enc`) as an installed system holds it: a golden envelope sealed once by
/// `EncryptedConfigurationStore.save` under a fixed test key and committed. Every later build must open it. AES-GCM uses a
/// random nonce, so the envelope is checked by opening it, not by re-sealing and comparing bytes.
struct EncryptedConfigurationStoreGoldenTests {
    private let scratch = ScratchFolder("envelope-golden")
    private struct FixedKeys: ConfigurationKeyProvider {
        let byte: UInt8
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: byte, count: 32)) }
    }
    private static let topic = "ConfigurationEnvelope"
    private static let name = "configuration-v1.enc"
    private static let keyIdentifier = "configuration-v1"
    private static let keys = FixedKeys(byte: 0x01)

    /// The golden bytes. Record mode seals the golden configuration twice (revision 2), as the daemon would after one edit.
    private func golden() async throws -> Data {
        var recorded: Data?
        if GoldenFile.isRecording {
            let url = try scratch.directory().appendingPathComponent("record.enc")
            let store = EncryptedConfigurationStore(url: url, keys: Self.keys)
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: nil)
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 1)
            recorded = try Data(contentsOf: url)
        }
        return try GoldenFile.data(Self.topic, Self.name, record: { try #require(recorded) })
    }
    /// A working copy of the golden, so a test that saves never touches the committed file.
    private func copy(_ data: Data) throws -> URL {
        let url = try scratch.directory().appendingPathComponent("configuration.enc")
        try data.write(to: url)
        return url
    }
    private func envelope(_ data: Data) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private static func authenticatedData(_ envelope: [String: Any]) -> Data {
        let fields = [envelope["format"], envelope["version"], envelope["keyIdentifier"], envelope["revision"]].map { "\($0 ?? "")" }
        return Data(fields.joined(separator: "\u{0}").utf8)
    }
    private func assertLoadFails(_ data: Data, keys: FixedKeys = FixedKeys(byte: 0x01), _ message: Comment, sourceLocation: SourceLocation = #_sourceLocation)
        async throws
    {
        let store = EncryptedConfigurationStore(url: try copy(data), keys: keys)
        await #expect(throws: (any Error).self, message, sourceLocation: sourceLocation) { _ = try await store.load() }
    }

    /// Pins invariants.md D01 (a file written by an earlier build opens, with its revision and key identifier) and D09 inside it.
    @Test("the golden envelope opens under the fixed key")
    func theGoldenEnvelopeOpensUnderTheFixedKey() async throws {
        let store = EncryptedConfigurationStore(url: try copy(try await golden()), keys: Self.keys)
        let loaded = try await store.load()
        let stored = try #require(loaded)
        #expect(stored.revision == 2)
        #expect(stored.keyIdentifier == Self.keyIdentifier)
        #expect(try GoldenJSON.data(stored.configuration) == GoldenJSON.data(GoldenConfiguration.make()))
    }

    /// Pins invariants.md D01: envelope keys and values, the authenticated data and the plaintext encoding (sorted keys, ISO 8601).
    @Test("the envelope layout, authenticated data and plaintext encoding match the golden")
    func theEnvelopeLayoutAuthenticatedDataAndPlaintextEncodingMatchTheGolden() async throws {
        let data = try await golden()
        let fields = try envelope(data)
        #expect(Set(fields.keys) == ["format", "version", "keyIdentifier", "revision", "sealedData"])
        #expect(fields["format"] as? String == "OpenConnection.Configuration")
        #expect(fields["version"] as? Int == 1)
        #expect(fields["keyIdentifier"] as? String == Self.keyIdentifier)
        #expect(fields["revision"] as? Int == 2)
        // The envelope itself is compact JSON with sorted keys and the box as base64.
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix(#"{"format":"OpenConnection.Configuration","keyIdentifier":"configuration-v1","revision":2,"sealedData":""#), "\(text)")
        #expect(text.hasSuffix(#"","version":1}"#), "\(text)")

        let sealed = try #require(fields["sealedData"] as? String)
        let combined = try #require(Data(base64Encoded: sealed))
        let box = try AES.GCM.SealedBox(combined: combined)
        let key = try Self.keys.key(for: Self.keyIdentifier)
        #expect(Self.authenticatedData(fields) == Data("OpenConnection.Configuration\u{0}1\u{0}configuration-v1\u{0}2".utf8))
        let plaintext = try AES.GCM.open(box, using: key, authenticating: Self.authenticatedData(fields))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        #expect(try plaintext == encoder.encode(GoldenConfiguration.make()), "the plaintext is the configuration with sorted keys and ISO 8601 dates")
        #expect(!text.contains("example.com"), "only ciphertext is on disk")
    }

    /// Pins invariants.md D01: a changed header field, another key, another version or a damaged box is refused.
    @Test("a tampered header, a wrong key, a damaged box and an unknown version are refused")
    func aTamperedHeaderAWrongKeyADamagedBoxAndAnUnknownVersionAreRefused() async throws {
        let data = try await golden()
        for (field, value) in [("revision", 3 as Any), ("keyIdentifier", "configuration-v2"), ("format", "OpenConnection.Settings")] {
            var fields = try envelope(data)
            fields[field] = value
            try await assertLoadFails(try JSONSerialization.data(withJSONObject: fields), "changed \(field) must fail authentication")
        }
        try await assertLoadFails(data, keys: FixedKeys(byte: 0x02), "another key must fail authentication")
        var damaged = try envelope(data)
        let sealed = try #require(damaged["sealedData"] as? String)
        var box = try #require(Data(base64Encoded: sealed))
        box[box.count / 2] ^= 0x01
        damaged["sealedData"] = box.base64EncodedString()
        try await assertLoadFails(try JSONSerialization.data(withJSONObject: damaged), "a damaged box must fail authentication")

        var future = try envelope(data)
        future["version"] = 3
        let store = EncryptedConfigurationStore(url: try copy(try JSONSerialization.data(withJSONObject: future)), keys: Self.keys)
        await #expect(throws: ConfigurationStoreError.unsupportedVersion(3), "version 3 must be refused") { _ = try await store.load() }
    }

    /// Pins invariants.md D01: the next save over the golden file needs its revision and writes revision 3; a stale one is refused.
    @Test("saving over the golden continues its revision and refuses a stale one")
    func savingOverTheGoldenContinuesItsRevisionAndRefusesAStaleOne() async throws {
        let url = try copy(try await golden())
        let store = EncryptedConfigurationStore(url: url, keys: Self.keys)
        await #expect(throws: ConfigurationStoreError.revisionConflict(expected: 1, actual: 2), "a stale revision must be refused") {
            try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 1)
        }
        let revision = try await store.save(GoldenConfiguration.make(), keyIdentifier: Self.keyIdentifier, expectedRevision: 2)
        #expect(revision == 3)
        let reloaded = try await store.load()
        #expect(reloaded?.revision == 3)
        #expect(try envelope(try Data(contentsOf: url))["revision"] as? Int == 3)
    }
}
