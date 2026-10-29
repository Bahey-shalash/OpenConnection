import Clocks
import FileSystemPort
import Foundation
import Synchronization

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

/// What the updater needs of a store (DIP-GEO-01): the install record, a place to build the next database and the commit that makes it
/// the current one. The updater owns this protocol; `GeoDatabaseStore` is the real adapter and a test supplies one that fails.
public protocol GeoStoring: Sendable {
    func state() -> GeoState
    func updateState(_ change: (inout GeoState) -> Void) throws
    /// A fresh path on the volume the database will live on, so installing it is a rename.
    func stagingURL() -> URL
    /// Atomically makes `staged` the current database and keeps the one it replaces as the previous one. `staged` must already be validated.
    func install(staged: URL, record: GeoInstallRecord) throws
    /// Removes a file the updater made at a staging path (best effort).
    func discard(_ staged: URL)
}

/// Directory-owned database files: `geoip.ocgeo` (current), `geoip.ocgeo.previous` (last good) and `geo-state.json`. Installing a new
/// file is an atomic swap, so a reader sees the old or the new database and a crash never leaves neither. Where the volume cannot swap,
/// the install is a copy of the current file to the previous name followed by one rename (see `install`).
///
/// Every write, rename, swap, copy, listing and removal goes through the injected `FileSystem`. Reading the database itself (a mapped
/// 50 MB file, hashed in a stream) stays in `GeoDatabase`, which maps the file in place instead of copying it to the heap.
public final class GeoDatabaseStore: GeoStoring {
    public let directory: URL
    public let seed: URL?
    private let clock: any WallClock
    private let fileSystem: any FileSystem
    /// The state of an install whose record could not be written (BUG-GEO-02): the new database is already in place, so this is what
    /// `state()` reports until a write succeeds. Not persisted; after a restart `openCurrent` vouches for the file by its own hash.
    /// The lock also serializes every read and write of the directory, so each public method runs entirely inside `withLock`.
    private let unsavedState = Mutex<GeoState?>(nil)
    public var currentURL: URL { directory.appendingPathComponent("geoip.ocgeo") }
    public var previousURL: URL { directory.appendingPathComponent("geoip.ocgeo.previous") }
    public var stateURL: URL { directory.appendingPathComponent("geo-state.json") }

    /// - Parameters:
    ///   - seed: a database shipped with the product, copied in (after validation) when the directory has none.
    ///   - clock: stamps the install record of a seed copy.
    public init(directory: URL, seed: URL? = nil, clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem()) throws {
        try fileSystem.createDirectory(directory, mode: 0o700)
        self.directory = directory
        self.seed = seed
        self.clock = clock
        self.fileSystem = fileSystem
        removeLeftovers()
    }

    /// An update that was stopped half way leaves its download and its half-built database behind as hidden `.tmp` files, and a crash
    /// can leave the temporary file of a replace. The directory is the store's own, so every such file is removed when the store opens
    /// (a store is opened once per process, before any update runs). A directory that cannot be listed is left as it is.
    private func removeLeftovers() {
        guard let entries = try? fileSystem.list(directory) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(".") && entry.lastPathComponent.hasSuffix(".tmp") {
            try? fileSystem.remove(entry)
        }
    }

    public func state() -> GeoState {
        unsavedState.withLock { readState(unsaved: $0) }
    }
    private func readState(unsaved: GeoState?) -> GeoState {
        if let unsaved { return unsaved }
        guard let data = try? fileSystem.readIfPresent(stateURL), data.count <= 65_536 else { return GeoState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(GeoState.self, from: data)) ?? GeoState()
    }
    public func updateState(_ change: (inout GeoState) -> Void) throws {
        try unsavedState.withLock { unsaved in
            var value = readState(unsaved: unsaved)
            change(&value)
            try writeState(value)
            unsaved = nil
        }
    }
    private static func encode(_ value: GeoState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private func writeState(_ value: GeoState) throws {
        let data = try Self.encode(value)
        do {
            try fileSystem.replace(stateURL, with: data, mode: 0o600, durable: true)
        } catch {
            throw GeoError.downloadFailed("state file could not be replaced")
        }
    }

    /// The database to use: the current file, else the previous one, else the shipped seed (installed on the way). nil when none is usable.
    public func openCurrent() -> GeoDatabase? {
        unsavedState.withLock { unsaved in
            let recorded = readState(unsaved: unsaved)
            if let database = open(currentURL, vouchedBy: recorded.installed) { return database }
            if let database = open(previousURL, vouchedBy: recorded.previous) { return database }
            guard let seed, let database = try? GeoDatabase(contentsOf: seed) else { return nil }
            // Best effort: keep a private copy so updates swap against it. The seed itself serves lookups either way.
            let staged = stagingURL()
            do {
                try fileSystem.copy(seed, to: staged)
                try fileSystem.setMode(staged, mode: 0o600)
                try fileSystem.move(staged, to: currentURL)
            } catch {
                try? fileSystem.remove(staged)
                return database
            }
            var state = recorded
            state.installed = GeoInstallRecord(
                datasetMonth: database.metadata.datasetMonth, sourceURL: database.metadata.sourceURL, sourceSHA256: database.metadata.sourceSHA256,
                fileSHA256: database.contentSHA256, installedAt: clock.now(), ipv4Ranges: database.ipv4Ranges, ipv6Ranges: database.ipv6Ranges)
            try? writeState(state)
            return database
        }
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

    public func discard(_ staged: URL) { try? fileSystem.remove(staged) }

    /// Atomically makes `staged` the current database and keeps the one it replaces as the previous one. `staged` must already be validated.
    ///
    /// Where the volume has no atomic exchange (`swap` throws `unsupported`), the current database is first copied to a temporary name
    /// and renamed over the previous one (the current file is never touched, so it is never missing), and then `staged` is renamed over
    /// the current one. A failure at any step leaves the current database in place and usable: at worst the previous one is a copy of it.
    public func install(staged: URL, record: GeoInstallRecord) throws {
        try unsavedState.withLock { unsaved in
            do { try fileSystem.setMode(staged, mode: 0o600) } catch { throw GeoError.downloadFailed("database could not be prepared") }
            var previousRecord: GeoInstallRecord?
            if fileSystem.exists(currentURL) {
                do {
                    // The two trade places in one step; the old database then sits at the staging path.
                    try fileSystem.swap(staged, currentURL)
                    previousRecord = readState(unsaved: unsaved).installed
                    do { try fileSystem.move(staged, to: previousURL) } catch { try? fileSystem.remove(staged) }
                } catch FileSystemError.unsupported {
                    try installWithoutSwap(staged: staged)
                    previousRecord = readState(unsaved: unsaved).installed
                } catch {
                    throw GeoError.downloadFailed("database could not be swapped in")
                }
            } else {
                do { try fileSystem.move(staged, to: currentURL) } catch { throw GeoError.downloadFailed("database could not be installed") }
            }
            var state = readState(unsaved: unsaved)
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
                unsaved = nil
            } catch {
                unsaved = state
            }
        }
    }

    private func installWithoutSwap(staged: URL) throws {
        let keep = directory.appendingPathComponent(".previous-\(UUID().uuidString).tmp")
        do {
            try fileSystem.copy(currentURL, to: keep)
            try fileSystem.move(keep, to: previousURL)
            try fileSystem.move(staged, to: currentURL)
        } catch {
            try? fileSystem.remove(keep)
            throw GeoError.downloadFailed("database could not be installed")
        }
    }
}
