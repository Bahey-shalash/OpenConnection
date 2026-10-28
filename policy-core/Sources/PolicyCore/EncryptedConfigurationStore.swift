import Foundation
import CryptoKit

/// A host chooses key management. This library never prompts for or reads Keychain secrets.
public protocol ConfigurationKeyProvider: Sendable {
    func key(for identifier: String) throws -> SymmetricKey
}

public enum ConfigurationStoreError: Error, Equatable {
    case malformedEnvelope
    case unsupportedVersion(Int)
    case revisionConflict(expected: UInt64?, actual: UInt64?)
    case invalidKey
}

public struct StoredConfiguration: Sendable {
    public let configuration: Configuration
    public let revision: UInt64
    public let keyIdentifier: String
}

private struct ConfigurationEnvelope: Codable {
    var format: String
    var version: Int
    var keyIdentifier: String
    var revision: UInt64
    var sealedData: Data
    var authenticatedMetadata: Data { Data("\(format)\u{0}\(version)\u{0}\(keyIdentifier)\u{0}\(revision)".utf8) }
}

/// Serializes operations within one store instance; a production daemon must be the sole writer.
public actor EncryptedConfigurationStore {
    private let url: URL
    private let keys: any ConfigurationKeyProvider
    private let maximumBytes = 32 * 1024 * 1024
    public init(url: URL, keys: any ConfigurationKeyProvider) {
        self.url = url
        self.keys = keys
    }

    public func load() throws -> StoredConfiguration? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let length = attributes[.size] as? NSNumber, length.intValue <= maximumBytes else { throw ConfigurationStoreError.malformedEnvelope }
        let data = try Data(contentsOf: url)
        guard data.count <= maximumBytes else { throw ConfigurationStoreError.malformedEnvelope }
        let envelope = try JSONDecoder().decode(ConfigurationEnvelope.self, from: data)
        guard envelope.format == "OpenConnection.Configuration", !envelope.keyIdentifier.isEmpty, !envelope.keyIdentifier.contains("\0"), envelope.revision > 0
        else { throw ConfigurationStoreError.malformedEnvelope }
        guard envelope.version == 1 else { throw ConfigurationStoreError.unsupportedVersion(envelope.version) }
        let key = try keys.key(for: envelope.keyIdentifier)
        guard key.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        let box = try AES.GCM.SealedBox(combined: envelope.sealedData)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: envelope.authenticatedMetadata)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let configuration = try decoder.decode(Configuration.self, from: plaintext)
        try configuration.validate()
        return StoredConfiguration(configuration: configuration, revision: envelope.revision, keyIdentifier: envelope.keyIdentifier)
    }

    /// nil expects a new file; updates require the revision read by the caller.
    @discardableResult
    public func save(_ configuration: Configuration, keyIdentifier: String, expectedRevision: UInt64?) throws -> UInt64 {
        try configuration.validate()
        guard !keyIdentifier.isEmpty, !keyIdentifier.contains("\0") else { throw ConfigurationStoreError.malformedEnvelope }
        let current = try load()
        guard current?.revision == expectedRevision else {
            throw ConfigurationStoreError.revisionConflict(expected: expectedRevision, actual: current?.revision)
        }
        guard current?.revision != UInt64.max else { throw ConfigurationStoreError.malformedEnvelope }
        let revision = (current?.revision ?? 0) + 1
        let key = try keys.key(for: keyIdentifier)
        guard key.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(configuration)
        var envelope = ConfigurationEnvelope(
            format: "OpenConnection.Configuration", version: 1, keyIdentifier: keyIdentifier, revision: revision, sealedData: Data())
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: envelope.authenticatedMetadata)
        guard let combined = sealed.combined else { throw ConfigurationStoreError.malformedEnvelope }
        envelope.sealedData = combined
        let output = try encoder.encode(envelope)
        guard output.count <= maximumBytes else { throw ConfigurationStoreError.malformedEnvelope }
        // Only ciphertext is written to a temporary file. The caller owns/creates the directory.
        try output.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return revision
    }
}
