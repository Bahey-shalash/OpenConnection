import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore

/// JSON persistence in a caller-supplied directory. Every write is atomic and synced (`FileSystem.replace`: temp file, fsync,
/// rename, directory fsync) and the file has its final mode from the start.
/// Layout: `subscriptions.json` (records) and `last-good/<sha256(id)>.json` (last accepted rules per subscription).
/// Single-writer by design; not a cross-process transaction. The lock makes a read-modify-write one step for the callers in
/// this process; every stored property is immutable and `Sendable`, so no `@unchecked` is needed.
public final class SubscriptionStore: Sendable {
    struct Envelope: Codable {
        var version: Int
        var records: [SubscriptionRecord]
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
        return try loadLocked()
    }
    private func loadLocked() throws -> [SubscriptionRecord] {
        guard let data = try fileSystem.readIfPresent(recordsURL) else { return [] }
        let envelope = try Self.decoder.decode(Envelope.self, from: data)
        guard envelope.version == Self.formatVersion else { throw PolicyError.invalid("Unsupported online list store version \(envelope.version)") }
        return envelope.records
    }

    /// Read-modify-write under one lock. A store that cannot be read or decoded is never replaced: the body does not run.
    @discardableResult
    public func mutate<T>(_ body: (inout [SubscriptionRecord]) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var records = try loadLocked()
        let result = try body(&records)
        try write(Envelope(version: Self.formatVersion, records: records), to: recordsURL)
        return result
    }

    public func saveLastGood(_ rules: [Rule], id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try write(rules, to: lastGoodURL(id))
    }
    public func loadLastGood(id: String) throws -> [Rule]? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try fileSystem.readIfPresent(lastGoodURL(id)) else { return nil }
        return try Self.decoder.decode([Rule].self, from: data)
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
