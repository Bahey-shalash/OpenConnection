import Foundation
import CryptoKit
import PolicyCore

/// Encrypted, versioned store for the app's opaque settings object. Same design as `EncryptedConfigurationStore`
/// (AES-256-GCM, authenticated format/version/key ID/revision, atomic replace, 0600, stale revision rejected) but
/// a separate file with its own revision, so settings edits never contend with rule edits. Our design.
public actor EncryptedSettingsStore {
    private struct Envelope: Codable {
        var format: String
        var version: Int
        var keyIdentifier: String
        var revision: UInt64
        var sealedData: Data
        var authenticatedMetadata: Data { Data("\(format)\u{0}\(version)\u{0}\(keyIdentifier)\u{0}\(revision)".utf8) }
    }
    public static let settingsFormat = "OpenConnection.Settings"
    /// The service state (active profile, last network) uses the same envelope with its own format name.
    public static let stateFormat = "OpenConnection.ServiceState"
    private let format: String
    private let url: URL
    private let keys: any ConfigurationKeyProvider
    private var keyIdentifier: String
    private let maximumBytes: Int
    /// - Parameter maximumBytes: size limit of the sealed plaintext. Settings keep the 256 KiB wire limit; other stores raise it.
    public init(
        url: URL, keys: any ConfigurationKeyProvider, keyIdentifier: String, format: String = EncryptedSettingsStore.settingsFormat,
        maximumBytes: Int = ConfigurationWire.maximumSettingsBytes
    ) {
        self.url = url
        self.keys = keys
        self.keyIdentifier = keyIdentifier
        self.format = format
        self.maximumBytes = maximumBytes
    }
    public var currentKeyIdentifier: String { keyIdentifier }

    /// nil when no file exists yet.
    public func load() throws -> (data: Data, revision: UInt64)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let length = attributes[.size] as? NSNumber, length.intValue <= maximumBytes + 4096 else { throw ConfigurationStoreError.malformedEnvelope }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
        guard envelope.format == format, envelope.keyIdentifier == keyIdentifier, envelope.revision > 0 else { throw ConfigurationStoreError.malformedEnvelope }
        guard envelope.version == 1 else { throw ConfigurationStoreError.unsupportedVersion(envelope.version) }
        let key = try keys.key(for: keyIdentifier)
        guard key.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.sealedData), using: key, authenticating: envelope.authenticatedMetadata)
        return (plaintext, envelope.revision)
    }

    /// `expectedRevision` is nil for a new file. Returns the new revision.
    @discardableResult
    public func save(_ data: Data, expectedRevision: UInt64?) throws -> UInt64 {
        guard data.count <= maximumBytes else { throw ServiceError.invalidConfiguration("Settings are too large") }
        let current = try load()
        guard current?.revision == expectedRevision else {
            throw ConfigurationStoreError.revisionConflict(expected: expectedRevision, actual: current?.revision)
        }
        guard current?.revision != UInt64.max else { throw ConfigurationStoreError.malformedEnvelope }
        let revision = (current?.revision ?? 0) + 1
        let key = try keys.key(for: keyIdentifier)
        guard key.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        var envelope = Envelope(format: format, version: 1, keyIdentifier: keyIdentifier, revision: revision, sealedData: Data())
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: envelope.authenticatedMetadata).combined else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        envelope.sealedData = combined
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(envelope).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return revision
    }

    /// Makes `identifier` the key for files written from now on (after a re-key, for a store whose file does not exist yet).
    public func adoptKeyIdentifier(_ identifier: String) { keyIdentifier = identifier }

    /// Re-encrypts the stored data under another key of the same provider and makes that key the store's key from now on.
    /// The old file stays valid until the atomic replace succeeds. A missing file stays missing. Throws when the new key is
    /// unknown or not 256 bits, or `expectedRevision` is stale. Returns the new revision (the old one plus one).
    @discardableResult
    public func rekey(to newIdentifier: String, expectedRevision: UInt64?) throws -> UInt64 {
        guard !newIdentifier.isEmpty, !newIdentifier.contains("\0") else { throw ConfigurationStoreError.invalidKey }
        guard let current = try load() else { return 0 }
        guard current.revision == expectedRevision else { throw ConfigurationStoreError.revisionConflict(expected: expectedRevision, actual: current.revision) }
        let newKey = try keys.key(for: newIdentifier)
        guard newKey.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        let revision = current.revision + 1
        var envelope = Envelope(format: format, version: 1, keyIdentifier: newIdentifier, revision: revision, sealedData: Data())
        guard let combined = try AES.GCM.seal(current.data, using: newKey, authenticating: envelope.authenticatedMetadata).combined else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        envelope.sealedData = combined
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(envelope).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        keyIdentifier = newIdentifier
        return revision
    }
}
