import CryptoKit
import Foundation

/// The content-derived rule IDs: of the two importers, and of the entries of a blocklist.
public enum RuleIdentity {
    /// An encoding failure throws instead of hashing empty data, which would give every rule the same ID (BUG-CORE-06).
    static func id(prefix: String, seed: Data = Data(), encoding: () throws -> Data) throws -> String {
        var input = seed
        input.append(try encoding())
        return prefix + SHA256.hash(data: input).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// What a blocklist entry names.
    public enum ListEntryKind: String, Sendable { case domain, address }

    /// The ID of one blocklist entry: the same entry in the same group has the same ID after every update, whatever the list's format.
    ///
    /// `b-` and 13 characters, because Swift stores a string of up to 15 bytes inside the value: a list of 150,000 names then has no
    /// memory of its own for its IDs (with the 64 hexadecimal digits used before, 17 MB). The 78 bits kept of the digest make the chance
    /// of two equal IDs in a list of a million entries less than one in 10^11; a list with one would be refused, not misread.
    public static func listEntry(groupID: String, kind: ListEntryKind, value: String) -> String {
        let digest = SHA256.hash(data: Data("\(groupID)\0\(kind.rawValue)\0\(value)".utf8))
        var bits = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var text = Array("b-".utf8)
        for index in 0..<13 {
            // Ten characters from the first eight bytes, three from the next four.
            if index == 10 { bits = digest.dropFirst(8).prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } << 32 }
            text.append(alphabet[Int(bits >> 58)])
            bits <<= 6
        }
        return String(decoding: text, as: UTF8.self)
    }
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
}
