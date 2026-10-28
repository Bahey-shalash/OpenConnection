import Foundation
import CryptoKit

/// Release-side helpers used by `make-appcast` (kept in the library so tests cover them).
public enum FeedBuilder {
    /// Input item: like `AppcastItem` but the hash and size may be computed from a local archive.
    public struct Input: Codable {
        public var version: Version
        public var build: Int
        public var channel: Channel
        public var minimumOS: Version
        public var releaseNotesURL: URL
        public var downloadURL: URL
        public var sha256: String?
        public var size: Int64?
        public var archive: String?
    }

    public static func sha256Hex(of file: URL) throws -> (hex: String, size: Int64) {
        let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }
        var hasher = SHA256(); var total: Int64 = 0
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d); total += Int64(d.count) }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), total)
    }

    public static func build(inputs: [Input], relativeTo base: URL, generatedAt: Date) throws -> Appcast {
        let items: [AppcastItem] = try inputs.map { i in
            var sha = i.sha256, size = i.size
            if let a = i.archive {
                let r = try sha256Hex(of: (a.hasPrefix("/") ? URL(fileURLWithPath: a) : base.appendingPathComponent(a)))
                sha = r.hex; size = r.size
            }
            guard let sha, let size else { throw UpdateError.malformedFeed("item \(i.version) needs sha256+size or an archive") }
            return AppcastItem(version: i.version, build: i.build, channel: i.channel, minimumOS: i.minimumOS,
                               releaseNotesURL: i.releaseNotesURL, downloadURL: i.downloadURL, sha256: sha, size: size)
        }
        return Appcast(generatedAt: generatedAt, items: items)
    }

    /// Private keys are a base64 32-byte seed in a file that only the owner may read.
    public static func loadPrivateKey(at url: URL) throws -> Curve25519.Signing.PrivateKey {
        var st = stat()
        guard stat(url.path, &st) == 0 else { throw UpdateError.malformedFeed("cannot read key file") }
        guard st.st_mode & 0o077 == 0 else { throw UpdateError.malformedFeed("key file must not be accessible to group or others (chmod 600)") }
        let text = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Data(base64Encoded: text), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: d) else {
            throw UpdateError.malformedFeed("key file is not a base64 Ed25519 seed")
        }
        return k
    }

    public static func writePrivateKey(_ key: Curve25519.Signing.PrivateKey, to url: URL) throws {
        let ok = FileManager.default.createFile(atPath: url.path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                                attributes: [.posixPermissions: 0o600])
        guard ok else { throw UpdateError.malformedFeed("cannot create \(url.path) (exists?)") }
    }
}
