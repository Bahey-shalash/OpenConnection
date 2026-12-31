import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore

/// JSON persistence in a caller-supplied directory. Every write is atomic and synced (`FileSystem.replace`: temp file, fsync,
/// rename, directory fsync) and the file has its final mode from the start.
/// Layout: `subscriptions.json` (records) and `last-good/<sha256(id)>.json` (last accepted rules per subscription).
/// Single-writer by design; not a cross-process transaction. The lock makes a read-modify-write one step for the callers in
/// this process; every stored property is immutable and `Sendable`, so no `@unchecked` is needed.
/// A records file that cannot be decoded, or is of another version, is renamed beside itself and the store starts empty, so one bad
/// file cannot block every list for good (CC-SUB-04). A file that cannot be read at all is an I/O failure and still throws.
public final class SubscriptionStore: Sendable {
    struct Envelope: Codable {
        var version: Int
        var records: [SubscriptionRecord]
        /// The name an unreadable store was set aside under, kept until a list is added again.
        var unreadableCopy: String?
    }
    public static let formatVersion = 1
    private let directory: URL
    private let fileSystem: any FileSystem
    private let lock = NSLock()

    /// The default `fileSystem` is the live one; the daemon's composition root is the one caller that relies on it.
    public init(directory: URL, fileSystem: any FileSystem = LiveFileSystem()) throws {
        guard (try? fileSystem.attributes(directory))?.kind == .directory else {
            throw PolicyError.invalid("The online list directory must exist")
        }
        self.directory = directory
        self.fileSystem = fileSystem
    }

    private var recordsURL: URL { directory.appendingPathComponent("subscriptions.json") }
    private func lastGoodURL(_ id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("last-good", isDirectory: true).appendingPathComponent(name + ".json")
    }

    public func load() throws -> [SubscriptionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked().records
    }
    /// The file name of a store that was set aside because it could not be read, or nil. It goes away when a list is added.
    public func unreadableCopy() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return try loadLocked().unreadableCopy
    }
    private func loadLocked() throws -> Envelope {
        guard let data = try fileSystem.readIfPresent(recordsURL) else { return Envelope(version: Self.formatVersion, records: []) }
        guard let envelope = try? Self.decoder.decode(Envelope.self, from: data), envelope.version == Self.formatVersion else {
            return try setAsideLocked()
        }
        return envelope
    }
    /// A failed rename throws, and nothing is written over the file. A failed write puts the file back, or the next start would find none and
    /// say nothing about the lists that are gone.
    private func setAsideLocked() throws -> Envelope {
        let kept = try fileSystem.moveAside(recordsURL, suffix: "unreadable")
        let empty = Envelope(version: Self.formatVersion, records: [], unreadableCopy: kept?.lastPathComponent)
        do { try write(empty, to: recordsURL) } catch {
            if let kept { try? fileSystem.move(kept, to: recordsURL) }
            throw error
        }
        return empty
    }

    /// Read-modify-write under one lock. A store that cannot be read is never replaced: the body does not run.
    @discardableResult
    public func mutate<T>(_ body: (inout [SubscriptionRecord]) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var envelope = try loadLocked()
        let result = try body(&envelope.records)
        if !envelope.records.isEmpty { envelope.unreadableCopy = nil }
        try write(envelope, to: recordsURL)
        return result
    }

    public func saveLastGood(_ rules: RuleList, id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try write(rules, to: lastGoodURL(id))
    }
    public func loadLastGood(id: String) throws -> RuleList? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try fileSystem.readIfPresent(lastGoodURL(id)) else { return nil }
        return try Self.decoder.decode(RuleList.self, from: data)
    }
    public func removeLastGood(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try fileSystem.remove(lastGoodURL(id))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o700)
        try fileSystem.replace(url, with: Self.encoder.encode(value), mode: 0o600, durable: true)
    }
    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
