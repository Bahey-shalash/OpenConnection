import Foundation
import CryptoKit
import PolicyCore

/// JSON persistence in a caller-supplied directory. Every write is atomic (temp file + rename).
/// Layout: `subscriptions.json` (records) and `last-good/<sha256(id)>.json` (last accepted rules per subscription).
/// Single-writer by design; not a cross-process transaction.
public final class SubscriptionStore: @unchecked Sendable {
    struct Envelope: Codable {
        var version: Int
        var records: [SubscriptionRecord]
    }
    public static let formatVersion = 1
    private let directory: URL
    private let lock = NSLock()

    public init(directory: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw PolicyError.invalid("The online list directory must exist")
        }
        self.directory = directory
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
        guard FileManager.default.fileExists(atPath: recordsURL.path) else { return [] }
        let envelope = try Self.decoder.decode(Envelope.self, from: Data(contentsOf: recordsURL))
        guard envelope.version == Self.formatVersion else { throw PolicyError.invalid("Unsupported online list store version \(envelope.version)") }
        return envelope.records
    }

    /// Read-modify-write under one lock.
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
        let url = lastGoodURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode([Rule].self, from: Data(contentsOf: url))
    }
    public func removeLastGood(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let url = lastGoodURL(id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.encoder.encode(value).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
