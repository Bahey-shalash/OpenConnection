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
    /// What `loadOrRestore` had to make good.
    public var repairs: Repairs = Repairs()

    public struct Repairs: Equatable, Sendable {
        /// The file was damaged and this is the version before it.
        public var previousVersion = false
        /// The blocklist groups whose file was damaged or missing. They are empty until the list is updated or imported again.
        public var emptiedLists: [String] = []
    }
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

    /// The stored configuration, exactly; anything wrong with it is an error.
    public func load() throws -> StoredConfiguration? { try load(url) { _, error in throw error } }

    /// The stored configuration for a service that has to start: a damaged file gives way to the version before it (`PreviousVersion`),
    /// and a damaged list is left out, since its updater puts it back. `StoredConfiguration.repairs` says what happened.
    public func loadOrRestore() throws -> StoredConfiguration? {
        var emptied: [String] = []
        let found = try PreviousVersion.read(url) { file in
            emptied = []
            return try load(file) { list, _ in
                emptied.append(list.groupID)
                // The same list saved again would have the same name, and must not find the damaged file there.
                try? FileManager.default.removeItem(at: listFolder.appendingPathComponent(list.file))
            }
        }
        guard let found else { return nil }
        var stored = found.value
        stored.repairs = StoredConfiguration.Repairs(previousVersion: found.restored, emptiedLists: emptied)
        return stored
    }

    /// `damagedList` throws, or returns to go on without that list.
    private func load(_ url: URL, damagedList: (SplitConfiguration.ListReference, any Error) throws -> Void) throws -> StoredConfiguration? {
        guard let file = try readFile(url) else { return nil }
        let envelope = file.envelope
        var parts = file.parts
        let key = try key(envelope.keyIdentifier)
        var lists: [[Rule]] = []
        var emptied = false
        for (slot, list) in parts.lists.enumerated() {
            do { lists.append(try readList(list, keyIdentifier: envelope.keyIdentifier, key: key)) } catch {
                guard PreviousVersion.isDamage(error) else { throw error }
                try damagedList(list, error)
                lists.append([])
                emptied = true
                parts.lists[slot].runs = []
            }
        }
        // The places count from the whole list, so without one of the lists the others follow the remaining rules.
        if emptied {
            parts.configuration.policy.rules += lists.joined()
            parts.lists = []
            lists = []
        }
        let configuration = try parts.joined(with: lists)
        try configuration.validate()
        return StoredConfiguration(configuration: configuration, revision: envelope.revision, keyIdentifier: envelope.keyIdentifier)
    }

    /// The file itself, opened and authenticated, without the lists it names.
    private func readFile(_ url: URL) throws -> (envelope: ConfigurationEnvelope, parts: SplitConfiguration)? {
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
        let replaced = try readFile(url)
        let current = replaced?.envelope.revision
        guard current == expectedRevision else { throw ConfigurationStoreError.revisionConflict(expected: expectedRevision, actual: current) }
        guard current != UInt64.max else { throw ConfigurationStoreError.malformedEnvelope }
        let revision = (current ?? 0) + 1
        let key = try key(keyIdentifier)
        var (parts, lists) = SplitConfiguration.split(validated.configuration)
        for (slot, rules) in lists.enumerated() { parts.lists[slot].file = try writeList(rules, keyIdentifier: keyIdentifier, key: key) }
        let output = try seal(parts, keyIdentifier: keyIdentifier, key: key, revision: revision)
        // Only ciphertext is written to a temporary file. The caller owns/creates the directory.
        var named = parts.lists
        if let replaced, replaced.envelope.keyIdentifier == keyIdentifier {
            try PreviousVersion.keep(url)
            named += replaced.parts.lists
        } else {
            PreviousVersion.drop(url)
        }
        try Self.writePrivately(output, to: url)
        removeLists(except: Set(named.map(\.file)))
        return revision
    }

    /// The bytes of the configuration file: the envelope around the encrypted parts.
    private func seal(_ parts: SplitConfiguration, keyIdentifier: String, key: SymmetricKey, revision: UInt64) throws -> Data {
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
        return output
    }

    // MARK: lists

    /// Writes the list unless the same one is there already, and returns the name of its file. The file is read to know that: one that was
    /// damaged since keeps its name, and leaving it would lose the list at the next start.
    private func writeList(_ rules: [Rule], keyIdentifier: String, key: SymmetricKey) throws -> String {
        let plaintext = try BlocklistFile.encode(rules)
        let name = BlocklistFile.name(of: plaintext, key: key)
        let file = listFolder.appendingPathComponent(name)
        if let stored = try? Self.contents(of: file, atMost: maximumListBytes),
            (try? BlocklistFile.open(stored, keyIdentifier: keyIdentifier, key: key)) == plaintext
        {
            return name
        }
        let sealed = try BlocklistFile.seal(plaintext, keyIdentifier: keyIdentifier, key: key)
        guard sealed.count <= maximumListBytes else { throw ConfigurationStoreError.malformedEnvelope }
        if mkdir(listFolder.path, 0o700) != 0, errno != EEXIST { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try Self.writePrivately(sealed, to: file)
        return name
    }

    private func readList(_ list: SplitConfiguration.ListReference, keyIdentifier: String, key: SymmetricKey) throws -> [Rule] {
        let file = listFolder.appendingPathComponent(try Self.checkedName(list.file))
        guard FileManager.default.fileExists(atPath: file.path) else { throw ConfigurationStoreError.malformedEnvelope }
        let sealed = try Self.contents(of: file, atMost: maximumListBytes)
        let rules = try BlocklistFile.decode(BlocklistFile.open(sealed, keyIdentifier: keyIdentifier, key: key), groupID: list.groupID)
        guard rules.count == list.count else { throw ConfigurationStoreError.malformedEnvelope }
        return rules
    }

    /// Deletes what neither the file nor its previous version names: lists replaced earlier, and what a save that was cut short left
    /// behind. A file that stays by accident only takes space, and the next save tries again.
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
