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
        try Self.writePrivately(output, to: url)
        return revision
    }

    /// Writes `data` to a temporary file in the same directory that is created with mode 0600, then renames it over `url`, so the
    /// file never exists with a wider mode, not even for an instant (BUG-CORE-08). `beforeRename` runs on the finished temporary file.
    static func writePrivately(_ data: Data, to url: URL, beforeRename: (URL) throws -> Void = { _ in }) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporary.path]) }
        close(descriptor)
        do {
            // The file exists with mode 0600, and writing to it in place keeps that mode.
            try data.write(to: temporary, options: [.completeFileProtectionUnlessOpen])
            try beforeRename(temporary)
            guard rename(temporary.path, url.path) == 0 else {
                let cause = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: cause])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
