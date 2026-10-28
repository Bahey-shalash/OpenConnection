import CryptoKit
import Foundation

/// The content-derived rule ID both importers use. An encoding failure throws instead of hashing empty data, which would give every
/// rule the same ID (BUG-CORE-06).
enum RuleIdentity {
    static func id(prefix: String, seed: Data = Data(), encoding: () throws -> Data) throws -> String {
        var input = seed
        input.append(try encoding())
        return prefix + SHA256.hash(data: input).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
