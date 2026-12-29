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
///
/// Version 1 of the file is the whole configuration. A configuration with a long blocklist is written as version 2: the file holds all
/// but the long lists (`SplitConfiguration`), and each list is a sealed file of its own in the folder `<file>.lists` (`BlocklistFile`),
/// written only when that list changed. The lists are written first and the file last, in one rename, so the file on disk always names
/// lists that are there, whenever the machine stops.
public actor EncryptedConfigurationStore {
    private static let format = "OpenConnection.Configuration"
    private let url: URL
    private var listFolder: URL { url.appendingPathExtension("lists") }
    private let keys: any ConfigurationKeyProvider
    private let maximumBytes = 32 * 1024 * 1024
    private let maximumListBytes = 256 * 1024 * 1024
    public init(url: URL, keys: any ConfigurationKeyProvider) {
        self.url = url
        self.keys = keys
    }

    public func load() throws -> StoredConfiguration? {
        guard let (envelope, parts) = try readFile() else { return nil }
        let key = try key(envelope.keyIdentifier)
        let lists = try parts.lists.map { list in
            let file = listFolder.appendingPathComponent(try Self.checkedName(list.file))
            let sealed = try Self.contents(of: file, atMost: maximumListBytes)
            return try BlocklistFile.decode(BlocklistFile.open(sealed, keyIdentifier: envelope.keyIdentifier, key: key), groupID: list.groupID)
        }
        let configuration = try parts.joined(with: lists)
        try configuration.validate()
        return StoredConfiguration(configuration: configuration, revision: envelope.revision, keyIdentifier: envelope.keyIdentifier)
    }

    /// The file itself, opened and authenticated, without the lists it names.
    private func readFile() throws -> (envelope: ConfigurationEnvelope, parts: SplitConfiguration)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let envelope = try JSONDecoder().decode(ConfigurationEnvelope.self, from: Self.contents(of: url, atMost: maximumBytes))
        guard envelope.format == Self.format, !envelope.keyIdentifier.isEmpty, !envelope.keyIdentifier.contains("\0"), envelope.revision > 0
        else { throw ConfigurationStoreError.malformedEnvelope }
        guard (1...2).contains(envelope.version) else { throw ConfigurationStoreError.unsupportedVersion(envelope.version) }
        let box = try AES.GCM.SealedBox(combined: envelope.sealedData)
        let plaintext = try AES.GCM.open(box, using: key(envelope.keyIdentifier), authenticating: envelope.authenticatedMetadata)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard envelope.version == 1 else { return (envelope, try decoder.decode(SplitConfiguration.self, from: plaintext)) }
        return (envelope, SplitConfiguration(configuration: try decoder.decode(Configuration.self, from: plaintext), lists: []))
    }

    /// nil expects a new file; updates require the revision read by the caller.
    @discardableResult
    public func save(_ configuration: Configuration, keyIdentifier: String, expectedRevision: UInt64?) throws -> UInt64 {
        try save(configuration.validated(), keyIdentifier: keyIdentifier, expectedRevision: expectedRevision)
    }

    /// The same for a configuration the caller has already validated, which with long lists is half of the work.
    @discardableResult
    public func save(_ validated: ValidatedConfiguration, keyIdentifier: String, expectedRevision: UInt64?) throws -> UInt64 {
        guard !keyIdentifier.isEmpty, !keyIdentifier.contains("\0") else { throw ConfigurationStoreError.malformedEnvelope }
        let current = try readFile()?.envelope.revision
        guard current == expectedRevision else { throw ConfigurationStoreError.revisionConflict(expected: expectedRevision, actual: current) }
        guard current != UInt64.max else { throw ConfigurationStoreError.malformedEnvelope }
        let revision = (current ?? 0) + 1
        let key = try key(keyIdentifier)
        var (parts, lists) = SplitConfiguration.split(validated.configuration)
        for (slot, rules) in lists.enumerated() { parts.lists[slot].file = try writeList(rules, keyIdentifier: keyIdentifier, key: key) }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try parts.lists.isEmpty ? encoder.encode(parts.configuration) : encoder.encode(parts)
        var envelope = ConfigurationEnvelope(
            format: Self.format, version: parts.lists.isEmpty ? 1 : 2, keyIdentifier: keyIdentifier, revision: revision, sealedData: Data())
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: envelope.authenticatedMetadata)
        guard let combined = sealed.combined else { throw ConfigurationStoreError.malformedEnvelope }
        envelope.sealedData = combined
        let output = try encoder.encode(envelope)
        guard output.count <= maximumBytes else { throw ConfigurationStoreError.malformedEnvelope }
        // Only ciphertext is written to a temporary file. The caller owns/creates the directory.
        try Self.writePrivately(output, to: url)
        removeLists(except: Set(parts.lists.map(\.file)))
        return revision
    }

    // MARK: lists

    /// Writes the list unless the same one is there already, and returns the name of its file.
    private func writeList(_ rules: [Rule], keyIdentifier: String, key: SymmetricKey) throws -> String {
        let plaintext = try BlocklistFile.encode(rules)
        let name = BlocklistFile.name(of: plaintext, key: key)
        let file = listFolder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: file.path) else { return name }
        let sealed = try BlocklistFile.seal(plaintext, keyIdentifier: keyIdentifier, key: key)
        guard sealed.count <= maximumListBytes else { throw ConfigurationStoreError.malformedEnvelope }
        if mkdir(listFolder.path, 0o700) != 0, errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try Self.writePrivately(sealed, to: file)
        return name
    }

    /// Deletes what the file no longer names: replaced lists, and what a save that was cut short left behind. A file that stays by accident
    /// only takes space, and the next save tries again.
    private func removeLists(except kept: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: listFolder.path) else { return }
        for name in names where !kept.contains(name) { try? FileManager.default.removeItem(at: listFolder.appendingPathComponent(name)) }
        if kept.isEmpty { rmdir(listFolder.path) }
    }

    /// A name read from the file may only point into the list folder.
    private static func checkedName(_ name: String) throws -> String {
        guard name.hasSuffix(".list"), !name.contains("/") else { throw ConfigurationStoreError.malformedEnvelope }
        return name
    }

    // MARK: files

    private func key(_ identifier: String) throws -> SymmetricKey {
        let key = try keys.key(for: identifier)
        guard key.bitCount == 256 else { throw ConfigurationStoreError.invalidKey }
        return key
    }
    private static func contents(of file: URL, atMost limit: Int) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard let length = attributes[.size] as? NSNumber, length.intValue <= limit else { throw ConfigurationStoreError.malformedEnvelope }
        let data = try Data(contentsOf: file)
        guard data.count <= limit else { throw ConfigurationStoreError.malformedEnvelope }
        return data
    }

    /// Puts the bytes on the disk before the rename makes the file count, so a power cut leaves the old file or the new one, never an empty one.
    private static func flush(_ file: URL) throws {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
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
            try flush(temporary)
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
