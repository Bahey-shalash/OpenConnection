import Foundation
import CryptoKit

public enum Channel: String, Codable, Sendable, CaseIterable {
    case stable, beta
}

/// One release in the feed.
public struct AppcastItem: Codable, Equatable, Sendable {
    public var version: Version
    public var build: Int
    public var channel: Channel
    public var minimumOS: Version
    public var releaseNotesURL: URL
    public var downloadURL: URL
    /// Lowercase hex SHA-256 of the downloaded file.
    public var sha256: String
    /// Exact byte size of the downloaded file.
    public var size: Int64

    public init(
        version: Version, build: Int, channel: Channel, minimumOS: Version,
        releaseNotesURL: URL, downloadURL: URL, sha256: String, size: Int64
    ) {
        self.version = version
        self.build = build
        self.channel = channel
        self.minimumOS = minimumOS
        self.releaseNotesURL = releaseNotesURL
        self.downloadURL = downloadURL
        self.sha256 = sha256.lowercased()
        self.size = size
    }
}

/// The signed content. `generatedAt` only ever moves forward on the client (replay protection).
public struct Appcast: Codable, Equatable, Sendable {
    public static let currentSchema = 1
    public var schema: Int
    public var generatedAt: Date
    public var items: [AppcastItem]

    public init(generatedAt: Date, items: [AppcastItem], schema: Int = Appcast.currentSchema) {
        self.schema = schema
        self.generatedAt = generatedAt
        self.items = items
    }

    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Structural checks that do not depend on the network: HTTPS everywhere, sane hash, sizes.
    public func validate() throws {
        guard schema == Appcast.currentSchema else { throw UpdateError.malformedFeed("schema \(schema)") }
        for item in items {
            try URLPolicy.requireHTTPS(item.downloadURL)
            try URLPolicy.requireHTTPS(item.releaseNotesURL)
            guard item.sha256.count == 64, item.sha256.allSatisfy({ $0.isHexDigit }) else {
                throw UpdateError.malformedFeed("bad sha256 for \(item.version)")
            }
            guard item.size > 0, item.build > 0 else { throw UpdateError.malformedFeed("bad size or build for \(item.version)") }
        }
    }
}

/// On-the-wire form: the exact payload bytes are signed, so no canonicalisation is needed.
public struct SignedAppcast: Codable, Equatable, Sendable {
    /// Base64 of the UTF-8 JSON of `Appcast`.
    public var payload: String
    /// Base64 Ed25519 signature over the decoded payload bytes.
    public var signature: String
    public init(payload: String, signature: String) {
        self.payload = payload
        self.signature = signature
    }
}

/// Public key pinned in the app. Construct from the base64 text printed by `make-appcast keygen`.
public struct PinnedKey: Sendable {
    public let key: Curve25519.Signing.PublicKey
    public init(base64: String) throws {
        guard let d = Data(base64Encoded: base64.trimmingCharacters(in: .whitespacesAndNewlines)),
            let k = try? Curve25519.Signing.PublicKey(rawRepresentation: d)
        else {
            throw UpdateError.malformedFeed("bad pinned public key")
        }
        key = k
    }
    public init(_ key: Curve25519.Signing.PublicKey) { self.key = key }
}

public enum AppcastSigner {
    public static func sign(_ appcast: Appcast, with key: Curve25519.Signing.PrivateKey) throws -> SignedAppcast {
        try appcast.validate()
        let bytes = try Appcast.makeEncoder().encode(appcast)
        let sig = try key.signature(for: bytes)
        return SignedAppcast(payload: bytes.base64EncodedString(), signature: sig.base64EncodedString())
    }

    public static func encode(_ signed: SignedAppcast) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(signed)
    }
}

public enum AppcastVerifier {
    /// Decodes the envelope, checks the Ed25519 signature first, and only then parses the payload.
    public static func verify(_ data: Data, pinned: PinnedKey) throws -> Appcast {
        guard let env = try? JSONDecoder().decode(SignedAppcast.self, from: data),
            let payload = Data(base64Encoded: env.payload),
            let sig = Data(base64Encoded: env.signature)
        else {
            throw UpdateError.malformedFeed("envelope")
        }
        guard pinned.key.isValidSignature(sig, for: payload) else { throw UpdateError.invalidFeedSignature }
        guard let cast = try? Appcast.makeDecoder().decode(Appcast.self, from: payload) else {
            throw UpdateError.malformedFeed("payload")
        }
        try cast.validate()
        return cast
    }
}

public enum URLPolicy {
    public static func requireHTTPS(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            throw UpdateError.insecureURL(url.absoluteString)
        }
    }
    public static func requireAllowed(_ url: URL, hosts: Set<String>) throws {
        try requireHTTPS(url)
        if !hosts.isEmpty, !hosts.contains(url.host!.lowercased()) { throw UpdateError.disallowedHost(url.host!) }
    }
}
