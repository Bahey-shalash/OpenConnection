import Clocks
import FileSystemPort
import Foundation
import Synchronization
import os

/// Where the package says what went wrong with its own files. The text is fixed words and file names, never anything a person did.
public enum GeoLog {
    public static let standard: @Sendable (String) -> Void = { text in
        Logger(subsystem: "local.openconnection", category: "config").error("\(text, privacy: .public)")
    }
}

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
/// 50 MB file, hashed in a stream) stays in `GeoDatabase`, which maps the file in place instead of copying it to the heap. The seed is
/// read by `GeoSeedFile`, because it lies in a folder that others may write to.
public final class GeoDatabaseStore: GeoStoring {
    public let directory: URL
    public let seed: URL?
    private let clock: any WallClock
    private let fileSystem: any FileSystem
    private let log: @Sendable (String) -> Void

    private struct Memory {
        /// A state that could not be written: the record of an install whose new database is already in place (BUG-GEO-02), or the
        /// fresh state that replaces a damaged file. `state()` reports it until a write succeeds. Not persisted; after a restart
        /// `openCurrent` vouches for the database by its own hash.
        var unsaved: GeoState?
        /// The state file cannot be used and has not been moved aside yet, so it must not be written over.
        var damagedFileInPlace = false
    }

    /// The lock also serializes every read and write of the directory, so each public method runs entirely inside `withLock`.
    private let memory = Mutex(Memory())
    public var currentURL: URL { directory.appendingPathComponent("geoip.ocgeo") }
    public var previousURL: URL { directory.appendingPathComponent("geoip.ocgeo.previous") }
    public var stateURL: URL { directory.appendingPathComponent("geo-state.json") }

    /// - Parameters:
    ///   - seed: a database shipped with the product, copied in (after validation) when the directory has none.
    ///   - clock: stamps the install record of a seed copy.
    ///   - log: told when the state file cannot be used or written.
    public init(
        directory: URL, seed: URL? = nil, clock: any WallClock = SystemClock(), fileSystem: any FileSystem = LiveFileSystem(),
        log: @escaping @Sendable (String) -> Void = GeoLog.standard
    ) throws {
        try fileSystem.createDirectory(directory, mode: 0o700)
        self.directory = directory
        self.seed = seed
        self.clock = clock
        self.fileSystem = fileSystem
        self.log = log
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
        memory.withLock { readState(&$0) }
    }
    private func readState(_ memory: inout Memory) -> GeoState {
        if let unsaved = memory.unsaved { return unsaved }
        do {
            guard let data = try fileSystem.readIfPresent(stateURL) else { return GeoState() }
            guard data.count <= 65_536 else { return replaceUnusableState("is too large", &memory) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(GeoState.self, from: data)
        } catch {
            return replaceUnusableState("cannot be read or is damaged", &memory)
        }
    }

    /// CC-GEO-03: a state file that cannot be used is renamed, never written over. When the last attempt was is then unknown, so the
    /// new state counts one as failed just now, and the retry delay applies as after any failure.
    private func replaceUnusableState(_ problem: String, _ memory: inout Memory) -> GeoState {
        let now = clock.now()
        var state = GeoState()
        state.lastAttemptAt = now
        state.lastFailureAt = now
        state.lastFailure = "the state file was unusable"
        memory.unsaved = state
        memory.damagedFileInPlace = true
        log("geo-state.json \(problem)")
        do {
            try writeState(state, &memory)
            memory.unsaved = nil
        } catch {
            log("A new geo-state.json could not be written; the retry delay is kept in memory")
        }
        return state
    }

    public func updateState(_ change: (inout GeoState) -> Void) throws {
        try memory.withLock { memory in
            var value = readState(&memory)
            change(&value)
            try writeState(value, &memory)
            memory.unsaved = nil
        }
    }
    private static func encode(_ value: GeoState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    private func writeState(_ value: GeoState, _ memory: inout Memory) throws {
        let data = try Self.encode(value)
        do {
            if memory.damagedFileInPlace {
                if let kept = try fileSystem.moveAside(stateURL, suffix: "damaged") { log("The unusable state file is kept as \(kept.lastPathComponent)") }
                memory.damagedFileInPlace = false
            }
            try fileSystem.replace(stateURL, with: data, mode: 0o600, durable: true)
        } catch {
            throw GeoError.downloadFailed("state file could not be replaced")
        }
    }

    /// The database to use: the current file, else the previous one, else the shipped seed (installed on the way). A seed of a later month
    /// than the file in place (the app was updated) is installed over it. nil when none is usable.
    /// The install record is left naming that database: the updater goes by its month, and a record left over from a file that is gone
    /// would keep that month from being fetched again.
    public func openCurrent() -> GeoDatabase? {
        memory.withLock { memory in
            let installed = openInstalled(&memory)
            if let seed, installed.map({ isNewer(seed, than: $0) }) ?? true,
                let database = installSeed(seed, recorded: readState(&memory), &memory)
            {
                return database
            }
            var state = readState(&memory)
            if installed == nil, state.installed != nil {
                state.installed = nil
                note(state, &memory)
            }
            return installed
        }
    }

    private func isNewer(_ seed: URL, than database: GeoDatabase) -> Bool {
        GeoSeedFile.datasetSeconds(seed).map { $0 > Int64(database.datasetDate.timeIntervalSince1970) } ?? false
    }

    private func openInstalled(_ memory: inout Memory) -> GeoDatabase? {
        var state = readState(&memory)
        if let database = open(currentURL, vouchedBy: state.installed) {
            if state.installed?.fileSHA256 != database.contentSHA256 {
                state.installed = installRecord(of: database)
                note(state, &memory)
            }
            return database
        }
        guard let database = open(previousURL, vouchedBy: state.previous) else { return nil }
        // The unusable file goes, so that the next install does not keep it as the previous one in place of this one.
        do {
            try fileSystem.move(previousURL, to: currentURL)
            state.previous = nil
        } catch {
            log("The previous database could not be made the current one")
        }
        state.installed = installRecord(of: database)
        note(state, &memory)
        return database
    }

    private func installRecord(of database: GeoDatabase) -> GeoInstallRecord {
        GeoInstallRecord(
            datasetMonth: database.metadata.datasetMonth, sourceURL: database.metadata.sourceURL, sourceSHA256: database.metadata.sourceSHA256,
            fileSHA256: database.contentSHA256, installedAt: clock.now(), ipv4Ranges: database.ipv4Ranges, ipv6Ranges: database.ipv6Ranges)
    }

    /// Writes the state, and keeps it in memory when that fails.
    private func note(_ state: GeoState, _ memory: inout Memory) {
        do {
            try writeState(state, &memory)
            memory.unsaved = nil
        } catch {
            memory.unsaved = state
            log("The record of the database in use could not be written; it is kept in memory")
        }
    }

    /// Copies the shipped database into the directory and opens the copy. The app's owner may be able to write in the app, and the daemon
    /// runs as root, so the seed is read once without following a link, into a file of the store's own, and it is that file which is checked
    /// and then installed: nothing here changes the mode of, or maps, a file somebody else can swap. The copy and its hash go piece by piece.
    private func installSeed(_ seed: URL, recorded: GeoState, _ memory: inout Memory) -> GeoDatabase? {
        let staged = stagingURL()
        defer { discard(staged) }
        let database: GeoDatabase
        do {
            guard try GeoSeedFile.copy(seed, to: staged, using: fileSystem) else { return nil }
            database = try GeoDatabase(contentsOf: staged)
            try fileSystem.move(staged, to: currentURL)
        } catch let error as GeoError {
            log("The shipped database cannot be used: \(error)")
            return nil
        } catch {
            return seedInMemory(seed)
        }
        var state = recorded
        state.installed = installRecord(of: database)
        note(state, &memory)
        return database
    }

    /// Lookups still work when no copy can be written, from the seed's bytes in memory; the next start tries to write the copy again.
    private func seedInMemory(_ seed: URL) -> GeoDatabase? {
        do {
            guard let bytes = try GeoSeedFile.read(seed) else { return nil }
            let shipped = try GeoDatabase(data: bytes)
            log("The shipped database could not be copied and is used from memory")
            return shipped
        } catch {
            log("The shipped database cannot be used: \(error)")
            return nil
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
        try memory.withLock { memory in
            do { try fileSystem.setMode(staged, mode: 0o600) } catch { throw GeoError.downloadFailed("database could not be prepared") }
            var previousRecord: GeoInstallRecord?
            if fileSystem.exists(currentURL) {
                do {
                    // The two trade places in one step; the old database then sits at the staging path.
                    try fileSystem.swap(staged, currentURL)
                    previousRecord = readState(&memory).installed
                    do { try fileSystem.move(staged, to: previousURL) } catch { try? fileSystem.remove(staged) }
                } catch FileSystemError.unsupported {
                    try installWithoutSwap(staged: staged)
                    previousRecord = readState(&memory).installed
                } catch {
                    throw GeoError.downloadFailed("database could not be swapped in")
                }
            } else {
                do { try fileSystem.move(staged, to: currentURL) } catch { throw GeoError.downloadFailed("database could not be installed") }
            }
            var state = readState(&memory)
            state.previous = previousRecord ?? state.previous
            state.installed = record
            state.lastSuccessAt = record.installedAt
            state.lastFailure = nil
            state.lastFailureAt = nil
            // The swap above is the commit: the new database is in place whatever happens to the record. A failed write is therefore not
            // an install failure (the caller would report no update and never reload); the record is kept in memory and written with the
            // next successful state update.
            do {
                try writeState(state, &memory)
                memory.unsaved = nil
            } catch {
                memory.unsaved = state
                log("The record of the installed database could not be written; it is kept in memory")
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
