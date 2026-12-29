import Foundation
import CryptoKit
import PolicyCore
import PolicyWire

/// Encrypted, versioned store for the app's opaque settings object. Same design as `EncryptedConfigurationStore`
/// (AES-256-GCM, authenticated format/version/key ID/revision, atomic replace of a file created 0600, stale revision rejected) but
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
    /// The only envelope version this build reads and writes, for every format.
    static let envelopeVersion = 1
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
    public func load() throws -> (data: Data, revision: UInt64)? { try load(url) }

    /// The same for a service that has to start: a damaged file gives way to the version before it (`PreviousVersion`), with a log line.
    public func loadOrRestore() throws -> (data: Data, revision: UInt64, restored: Bool)? {
        guard let (stored, restored) = try PreviousVersion.read(url, load(_:)) else { return nil }
        if restored { Log.error(.config, "\(format): the file was damaged, so the version before it is in force", detail: url.path) }
        return (stored.data, stored.revision, restored)
    }

    private func load(_ url: URL) throws -> (data: Data, revision: UInt64)? {
        // Only "no such file" means nothing is stored yet. `fileExists` is false for every failure (a folder that cannot be searched, an
        // I/O error), and a save would then start over at revision 1 on top of the settings that are there.
        var status = stat()
        if lstat(url.path, &status) != 0 {
            let failure = errno
            guard failure == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
            return nil
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let length = attributes[.size] as? NSNumber, length.intValue <= maximumBytes + 4096 else { throw ConfigurationStoreError.malformedEnvelope }
        let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
        guard envelope.format == format, envelope.keyIdentifier == keyIdentifier, envelope.revision > 0 else { throw ConfigurationStoreError.malformedEnvelope }
        guard envelope.version == Self.envelopeVersion else { throw ConfigurationStoreError.unsupportedVersion(envelope.version) }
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
        var envelope = Envelope(format: format, version: Self.envelopeVersion, keyIdentifier: keyIdentifier, revision: revision, sealedData: Data())
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: envelope.authenticatedMetadata).combined else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        envelope.sealedData = combined
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let output = try encoder.encode(envelope)
        if current != nil { try PreviousVersion.keep(url) }
        try Self.writePrivately(output, to: url)
        return revision
    }

    /// Writes `data` to a temporary file in the same directory that is created with mode 0600, then renames it over `url`. The
    /// file never exists with a wider mode, not even for an instant (invariants D03), and no step that can fail follows the rename,
    /// so a thrown error always means the old file is still in place (BUG-SVC-07). `beforeRename` runs on the finished temporary file.
    static func writePrivately(_ data: Data, to url: URL, beforeRename: (URL) throws -> Void = { _ in }) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporary.path]) }
        // The umask can only narrow the mode; make it exactly 0600 so the owner can read the file back.
        let modeSet = fchmod(descriptor, 0o600) == 0
        close(descriptor)
        do {
            guard modeSet else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temporary.path]) }
            // The file exists with mode 0600, and writing to it in place keeps that mode.
            try data.write(to: temporary, options: [.completeFileProtectionUnlessOpen])
            try beforeRename(temporary)
            guard rename(temporary.path, url.path) == 0 else {
                let underlying = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: underlying])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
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
        var envelope = Envelope(format: format, version: Self.envelopeVersion, keyIdentifier: newIdentifier, revision: revision, sealedData: Data())
        guard let combined = try AES.GCM.seal(current.data, using: newKey, authenticating: envelope.authenticatedMetadata).combined else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        envelope.sealedData = combined
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try Self.writePrivately(encoder.encode(envelope), to: url)
        PreviousVersion.drop(url)
        keyIdentifier = newIdentifier
        return revision
    }
}
