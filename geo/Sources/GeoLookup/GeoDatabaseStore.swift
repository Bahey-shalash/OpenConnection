import Foundation
import Darwin

/// What was installed and where it came from. The hashes are the record the update procedure promises.
public struct GeoInstallRecord: Codable, Equatable, Sendable {
    public var datasetMonth: String
    public var sourceURL: String
    /// SHA-256 of the downloaded archive.
    public var sourceSHA256: String
    /// SHA-256 of the compact database content (the file's own trailer).
    public var fileSHA256: String
    public var installedAt: Date
    public var ipv4Ranges: Int
    public var ipv6Ranges: Int
}

public struct GeoState: Codable, Equatable, Sendable {
    public var installed: GeoInstallRecord?
    /// The last good database kept when a newer one was installed.
    public var previous: GeoInstallRecord?
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var lastFailureAt: Date?
    public var lastFailure: String?
    public init() {}
}

/// Directory-owned database files: `geoip.ocgeo` (current), `geoip.ocgeo.previous` (last good) and `geo-state.json`. Installing a new
/// file is an atomic swap, so a reader sees the old or the new database and a crash never leaves neither.
public final class GeoDatabaseStore: @unchecked Sendable {
    public let directory: URL
    public let seed: URL?
    private let lock = NSLock()
    /// The state of an install whose record could not be written (BUG-GEO-02): the new database is already in place, so this is what
    /// `state()` reports until a write succeeds. Not persisted; after a restart `openCurrent` vouches for the file by its own hash.
    private var unsavedState: GeoState?
    public var currentURL: URL { directory.appendingPathComponent("geoip.ocgeo") }
    public var previousURL: URL { directory.appendingPathComponent("geoip.ocgeo.previous") }
    public var stateURL: URL { directory.appendingPathComponent("geo-state.json") }

    /// - Parameter seed: a database shipped with the product, copied in (after validation) when the directory has none.
    public init(directory: URL, seed: URL? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.directory = directory
        self.seed = seed
    }

    public func state() -> GeoState {
        lock.lock()
        defer { lock.unlock() }
        return readState()
    }
    private func readState() -> GeoState {
        if let unsavedState { return unsavedState }
        guard let data = try? Data(contentsOf: stateURL), data.count <= 65_536 else { return GeoState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(GeoState.self, from: data)) ?? GeoState()
    }
    public func updateState(_ change: (inout GeoState) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        var value = readState()
        change(&value)
        try writeState(value)
        unsavedState = nil
    }
    private func writeState(_ value: GeoState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let temporary = directory.appendingPathComponent(".geo-state.\(UUID().uuidString).tmp")
        do {
            try encoder.encode(value).write(to: temporary)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, stateURL.path) == 0 else { throw GeoError.downloadFailed("state file could not be replaced") }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// The database to use: the current file, else the previous one, else the shipped seed (installed on the way). nil when none is usable.
    public func openCurrent() -> GeoDatabase? {
        lock.lock()
        defer { lock.unlock() }
        let recorded = readState()
        if let database = open(currentURL, vouchedBy: recorded.installed) { return database }
        if let database = open(previousURL, vouchedBy: recorded.previous) { return database }
        guard let seed, let database = try? GeoDatabase(contentsOf: seed) else { return nil }
        // Best effort: keep a private copy so updates swap against it. The seed itself serves lookups either way.
        let staged = stagingURL()
        if (try? FileManager.default.copyItem(at: seed, to: staged)) != nil, rename(staged.path, currentURL.path) == 0 {
            var state = readState()
            state.installed = GeoInstallRecord(
                datasetMonth: database.metadata.datasetMonth, sourceURL: database.metadata.sourceURL, sourceSHA256: database.metadata.sourceSHA256,
                fileSHA256: database.contentSHA256, installedAt: Date(), ipv4Ranges: database.ipv4Ranges, ipv6Ranges: database.ipv6Ranges)
            if let data = try? { () throws -> Data in
                let e = JSONEncoder()
                e.dateEncodingStrategy = .iso8601
                return try e.encode(state)
            }() {
                try? data.write(to: stateURL)
            }
        } else {
            try? FileManager.default.removeItem(at: staged)
        }
        return database
    }

    /// Opens a file in place. The whole-file hash (which streams 50 MB) runs only when the install record does not already vouch for it:
    /// installing verified the file once, so a start whose trailer matches the record skips it. Structure and bounds are still checked.
    private func open(_ url: URL, vouchedBy record: GeoInstallRecord?) -> GeoDatabase? {
        guard let database = try? GeoDatabase(contentsOf: url, verifyChecksum: false) else { return nil }
        if let record, record.fileSHA256 == database.contentSHA256 { return database }
        return (try? database.verifyFile(url)) == nil ? nil : database
    }

    /// A fresh path inside the directory (same volume, so the swap is a rename).
    public func stagingURL() -> URL { directory.appendingPathComponent(".incoming-\(UUID().uuidString).tmp") }

    /// Atomically makes `staged` the current database and keeps the one it replaces as the previous one. `staged` must already be validated.
    public func install(staged: URL, record: GeoInstallRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        let fileManager = FileManager.default
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        var previousRecord: GeoInstallRecord?
        if fileManager.fileExists(atPath: currentURL.path) {
            // RENAME_SWAP (2): current and staged trade places in one step; the old database then sits at the staging path.
            guard renamex_np(staged.path, currentURL.path, 2) == 0 else { throw GeoError.downloadFailed("database could not be swapped in") }
            previousRecord = readState().installed
            if rename(staged.path, previousURL.path) != 0 { try? fileManager.removeItem(at: staged) }
        } else {
            guard rename(staged.path, currentURL.path) == 0 else { throw GeoError.downloadFailed("database could not be installed") }
        }
        var state = readState()
        state.previous = previousRecord ?? state.previous
        state.installed = record
        state.lastSuccessAt = record.installedAt
        state.lastFailure = nil
        state.lastFailureAt = nil
        // The swap above is the commit: the new database is in place whatever happens to the record. A failed write is therefore not
        // an install failure (the caller would report no update and never reload); the record is kept in memory and written with the
        // next successful state update.
        do {
            try writeState(state)
            unsavedState = nil
        } catch {
            unsavedState = state
        }
    }
}
