import CryptoKit
import FileSystemPort
import Foundation

/// A counter kept outside the encrypted store files, used to notice that the store was replaced by an older copy.
///
/// The store writes its generation here after every committed change and compares on load: a store whose
/// generation is lower than the recorded one has been rolled back (an old snapshot or backup was restored, the
/// journal tail was cut off, or the files were deleted). This only works if the counter itself is not restored
/// together with the data. A counter file next to the store survives partial tampering but not a restore of the whole
/// directory; production use should supply an implementation backed by the Keychain or another location that
/// backups and restore tools do not touch.
public protocol GenerationCounterStore: Sendable {
    /// The last recorded generation, or nil when nothing was recorded yet.
    func load() throws -> UInt64?
    func store(_ generation: UInt64) throws
}

/// In-memory counter, for tests and for hosts that keep the value elsewhere.
public final class InMemoryGenerationCounter: GenerationCounterStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64?
    public init(_ initial: UInt64? = nil) { value = initial }
    public func load() throws -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    public func store(_ generation: UInt64) throws {
        lock.lock()
        value = generation
        lock.unlock()
    }
}

/// A 56-byte file: magic, little-endian generation, HMAC-SHA256 under a key derived from the store key.
/// The MAC detects corruption and edits by anyone without the key. It cannot stop someone who copies an older
/// valid counter file back, which is why the file should live somewhere a backup restore does not reach.
public struct FileGenerationCounter: GenerationCounterStore, @unchecked Sendable {
    static let magic = Array("OCTGEN01".utf8)
    public let url: URL
    private let macKey: SymmetricKey
    private let durable: Bool
    private let fileSystem: any FileSystem

    public init(url: URL, key: SymmetricKey, durable: Bool = true, fileSystem: any FileSystem = LiveFileSystem()) {
        self.url = url
        self.durable = durable
        self.fileSystem = fileSystem
        macKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: Data("openconnection.traffic.generation".utf8), outputByteCount: 32)
    }

    private func mac(_ body: [UInt8]) -> [UInt8] { Array(HMAC<SHA256>.authenticationCode(for: body, using: macKey)) }

    public func load() throws -> UInt64? {
        let stored: Data?
        do { stored = try fileSystem.readIfPresent(url) } catch { throw TrafficStatsError.io("read counter") }
        guard let stored else { return nil }
        let d = [UInt8](stored)
        guard d.count == 48, Array(d[0..<8]) == Self.magic else { throw TrafficStatsError.corrupt("generation counter") }
        let expected = mac(Array(d[0..<16]))
        // Constant-time comparison of the tag.
        var diff: UInt8 = 0
        for i in 0..<32 { diff |= expected[i] ^ d[16 + i] }
        guard diff == 0 else { throw TrafficStatsError.corrupt("generation counter authentication") }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(d[8 + i]) << UInt64(8 * i) }
        return v
    }

    public func store(_ generation: UInt64) throws {
        var body = Self.magic
        for i in 0..<8 { body.append(UInt8((generation >> UInt64(8 * i)) & 0xff)) }
        let out = Data(body + mac(body))
        // The one atomic replace, synced with its directory: after a crash the rename of the counter cannot be lost while the journal
        // it vouches for is durable (SRP-MON-06).
        do { try fileSystem.replace(url, with: out, mode: 0o600, durable: durable) } catch { throw TrafficStatsError.io("write counter") }
    }
}

/// Where `PersistentTrafficHistory` keeps its anti-rollback counter.
public enum GenerationProtection: Sendable {
    /// `traffic.generation` next to the store files: catches truncation, deleted files and a restored snapshot or
    /// journal, but not a restore of the whole directory.
    case directoryFile
    /// A host-provided store, ideally outside anything a backup restore touches (Keychain).
    case custom(GenerationCounterStore)
    /// No rollback detection (the behavior before this feature existed).
    case none
}
