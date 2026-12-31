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
        /// The file was damaged or gone and this is the version before it.
        public var previousVersion = false
        /// The blocklist groups whose file was damaged or missing, now or at an earlier start. They are empty until the list is updated or
        /// imported again.
        public var emptiedLists: [String] = []
        /// The blocklist groups that `loadOrRestore(leavingOutLists:)` left out. Their files are good and still named by the configuration.
        public var pausedLists: [String] = []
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
///
/// A list that was damaged is empty from then on, and the file says so (`SplitConfiguration.emptied`) until the group has rules again or is
/// deleted: a list the user imported has no updater to put it back. Its damaged file stays beside the others as `<name>.damaged` that long.
public actor EncryptedConfigurationStore {
    private static let format = "OpenConnection.Configuration"
    private let url: URL
    private var listFolder: URL { url.appendingPathExtension("lists") }
    private let keys: any ConfigurationKeyProvider
    private let maximumBytes = 32 * 1024 * 1024
    private let maximumListBytes = 256 * 1024 * 1024
    /// The groups whose list was lost. Written with the configuration.
    private var emptied: Set<String> = []
    /// The lists left out of memory (`loadOrRestore(leavingOutLists:)`), as the file names them, and the key they are under. Every save names them
    /// again, so a start without them never loses one.
    private var paused: (lists: [SplitConfiguration.ListReference], keyIdentifier: String) = ([], "")
    public init(url: URL, keys: any ConfigurationKeyProvider) {
        self.url = url
        self.keys = keys
    }

    /// The stored configuration, exactly; anything wrong with it is an error.
    public func load() throws -> StoredConfiguration? { try load(url) { _, error in throw error } }

    /// The stored configuration for a service that has to start: a damaged file, or one whose rules are not valid, gives way to the version
    /// before it (`PreviousVersion`), and a damaged list is left out, since its updater puts it back. `StoredConfiguration.repairs` says what
    /// happened.
    /// - Parameter leavingOutLists: leaves the long blocklists out of memory, for a service that keeps crashing. The disk keeps them, whatever is
    ///   saved meanwhile, until their group gets rules or is deleted.
    public func loadOrRestore(leavingOutLists: Bool = false) throws -> StoredConfiguration? {
        var lost: Set<String> = []
        let found = try PreviousVersion.read(url, isDamage: { PreviousVersion.isDamage($0) || $0 is PolicyError }) { file in
            lost = []
            paused = ([], "")
            return try load(file, leavingOutLists: leavingOutLists) { list, _ in
                lost.insert(list.groupID)
                // The same list saved again would have the same name, and must not find the damaged file there.
                let damaged = listFolder.appendingPathComponent(list.file)
                rename(damaged.path, damaged.appendingPathExtension(Self.damagedList).path)
            }
        }
        guard let found else { return nil }
        PreviousVersion.double(url)
        var stored = found.value
        emptied = Self.stillEmpty(lost.union(stored.repairs.emptiedLists), in: stored.configuration)
        stored.repairs = StoredConfiguration.Repairs(
            previousVersion: found.restored, emptiedLists: emptied.sorted(), pausedLists: paused.lists.map(\.groupID).sorted())
        return stored
    }

    /// Goes back to the version before the last change although the current file is good (`PreviousVersion.goBack`). `refuses` gets both
    /// versions, without their long lists.
    public func goBack(unless refuses: @Sendable (_ current: Configuration, _ earlier: Configuration) -> Bool) throws -> Bool {
        try PreviousVersion.goBack(
            url,
            { file in
                guard let configuration = try readFile(file)?.parts.configuration else { return nil }
                try configuration.validate()
                return configuration
            }, unless: refuses)
    }

    /// The groups of `groups` that exist and have no rules.
    private static func stillEmpty(_ groups: Set<String>, in configuration: Configuration) -> Set<String> {
        guard !groups.isEmpty else { return [] }
        let existing = Set((configuration.policy.groups ?? []).map(\.id))
        return groups.intersection(existing).subtracting(configuration.policy.rules.countsByGroup.keys)
    }

    /// `damagedList` throws, or returns to go on without that list.
    private func load(
        _ url: URL, leavingOutLists: Bool = false, damagedList: (SplitConfiguration.ListReference, any Error) throws -> Void
    ) throws -> StoredConfiguration? {
        guard let file = try readFile(url) else { return nil }
        let envelope = file.envelope
        var parts = file.parts
        if leavingOutLists {
            paused = (parts.lists, envelope.keyIdentifier)
            parts.lists = []
        }
        let key = try key(envelope.keyIdentifier)
        var lists: [RuleList] = []
        var incomplete = false
        for (slot, list) in parts.lists.enumerated() {
            do { lists.append(try readList(list, keyIdentifier: envelope.keyIdentifier, key: key)) } catch {
                guard PreviousVersion.isDamage(error) else { throw error }
                try damagedList(list, error)
                lists.append(RuleList())
                incomplete = true
                parts.lists[slot].runs = []
            }
        }
        // The places count from the whole list, so without one of the lists the others follow the remaining rules.
        if incomplete {
            parts.configuration.policy.rules += lists.joined()
            parts.lists = []
            lists = []
        }
        let configuration = try parts.joined(with: lists)
        try configuration.validate()
        return StoredConfiguration(
            configuration: configuration, revision: envelope.revision, keyIdentifier: envelope.keyIdentifier,
            repairs: StoredConfiguration.Repairs(emptiedLists: parts.emptied ?? []))
    }

    /// The file itself, opened and authenticated, without the lists it names.
    private func readFile(_ url: URL) throws -> (envelope: ConfigurationEnvelope, parts: SplitConfiguration)? {
        guard try PrivateFile.exists(url) else { return nil }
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
        let stillLost = Self.stillEmpty(emptied, in: validated.configuration)
        if !stillLost.isEmpty { parts.emptied = stillLost.sorted() }
        for (slot, rules) in lists.enumerated() { parts.lists[slot].file = try writeList(rules, keyIdentifier: keyIdentifier, key: key) }
        let stillPaused = try pausedLists(in: validated.configuration, keyIdentifier: keyIdentifier, key: key)
        for list in stillPaused { parts.append(list) }
        let output = try seal(parts, keyIdentifier: keyIdentifier, key: key, revision: revision)
        // Only ciphertext is written to a temporary file. The caller owns/creates the directory.
        var named = parts.lists
        if let replaced, replaced.envelope.keyIdentifier == keyIdentifier {
            try PreviousVersion.keep(url)
            named += replaced.parts.lists
        } else {
            PreviousVersion.drop(url)
        }
        try PrivateFile.write(output, to: url)
        PreviousVersion.double(url)
        // Only now: a list that did not reach the disk is still lost.
        emptied = stillLost
        paused = (stillPaused, keyIdentifier)
        removeLists(except: Set(named.map(\.file)))
        return revision
    }

    /// The bytes of the configuration file: the envelope around the encrypted parts.
    private func seal(_ parts: SplitConfiguration, keyIdentifier: String, key: SymmetricKey, revision: UInt64) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let whole = parts.lists.isEmpty && parts.emptied == nil
        let plaintext = try whole ? encoder.encode(parts.configuration) : encoder.encode(parts)
        var envelope = ConfigurationEnvelope(
            format: Self.format, version: whole ? 1 : 2, keyIdentifier: keyIdentifier, revision: revision, sealedData: Data())
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: envelope.authenticatedMetadata)
        guard let combined = sealed.combined else { throw ConfigurationStoreError.malformedEnvelope }
        envelope.sealedData = combined
        let output = try encoder.encode(envelope)
        guard output.count <= maximumBytes else { throw ConfigurationStoreError.malformedEnvelope }
        return output
    }

    // MARK: lists

    /// The entries that the person had switched off in a list that was left out of memory. Read from the disk now, for a new version of the list.
    public func switchedOffIDs(inPausedList groupID: String) throws -> Set<String> {
        guard let list = paused.lists.first(where: { $0.groupID == groupID }) else { return [] }
        return try readList(list, keyIdentifier: paused.keyIdentifier, key: key(paused.keyIdentifier)).switchedOffIDs
    }

    /// The lists left out of memory whose group is still there and has no rules of its own, under `keyIdentifier`.
    private func pausedLists(
        in configuration: Configuration, keyIdentifier: String, key: SymmetricKey
    ) throws -> [SplitConfiguration.ListReference] {
        let waiting = Self.stillEmpty(Set(paused.lists.map(\.groupID)), in: configuration)
        let lists = paused.lists.filter { waiting.contains($0.groupID) }
        guard !lists.isEmpty, paused.keyIdentifier != keyIdentifier else { return lists }
        let old = try self.key(paused.keyIdentifier)
        return try lists.map { list in
            var moved = list
            moved.file = try writeList(readList(list, keyIdentifier: paused.keyIdentifier, key: old), keyIdentifier: keyIdentifier, key: key)
            return moved
        }
    }

    /// Writes the list unless the same one is there already, and returns the name of its file. The file is read to know that: one that was
    /// damaged since keeps its name, and leaving it would lose the list at the next start.
    private func writeList(_ rules: RuleList, keyIdentifier: String, key: SymmetricKey) throws -> String {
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
        try PrivateFile.write(sealed, to: file)
        return name
    }

    private func readList(_ list: SplitConfiguration.ListReference, keyIdentifier: String, key: SymmetricKey) throws -> RuleList {
        let file = listFolder.appendingPathComponent(try Self.checkedName(list.file))
        guard try PrivateFile.exists(file) else { throw ConfigurationStoreError.malformedEnvelope }
        let sealed = try Self.contents(of: file, atMost: maximumListBytes)
        let rules = try BlocklistFile.decode(BlocklistFile.open(sealed, keyIdentifier: keyIdentifier, key: key), groupID: list.groupID)
        guard rules.count == list.count else { throw ConfigurationStoreError.malformedEnvelope }
        return rules
    }

    private static let damagedList = "damaged"

    /// Deletes what neither the file nor its previous version names: lists replaced earlier, and what a save that was cut short left
    /// behind. The damaged files stay as long as a lost list is not back. A file that stays by accident only takes space, and the next save
    /// tries again.
    private func removeLists(except kept: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: listFolder.path) else { return }
        for name in names where !kept.contains(name) && (emptied.isEmpty || !name.hasSuffix("." + Self.damagedList)) {
            try? FileManager.default.removeItem(at: listFolder.appendingPathComponent(name))
        }
        // Only an empty folder goes.
        rmdir(listFolder.path)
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
}
