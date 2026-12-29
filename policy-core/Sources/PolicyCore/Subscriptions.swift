import Foundation
import CryptoKit

public struct BlocklistParseResult: Sendable {
    public var domains: [String]
    public var rejectedLineNumbers: [Int]
}

public enum BlocklistParser {
    /// Parses plain domain and hosts-file lists. No network requests or vendor-format assumptions.
    public static func parse(_ data: Data) throws -> BlocklistParseResult {
        guard data.count <= 16 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw PolicyError.invalid("Blocklist must be UTF-8 and at most 16 MiB")
        }
        var domains = Set<String>()
        var rejected: [Int] = []
        for (index, original) in splitLines(text).enumerated() {
            let line = original.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0].trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") { continue }
            guard line.utf8.count <= 4096 else {
                rejected.append(index + 1)
                continue
            }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            let candidates: [String]
            if fields.count > 1, ["0.0.0.0", "127.0.0.1", "::", "::1"].contains(fields[0]) {
                candidates = Array(fields.dropFirst())
            } else if fields.count == 1 {
                candidates = fields
            } else {
                rejected.append(index + 1)
                continue
            }
            let normalized = candidates.compactMap { HostnameNormalizer.aceName($0, trailingDot: .stripOne) }
            guard normalized.count == candidates.count, normalized.allSatisfy(validDomain) else {
                rejected.append(index + 1)
                continue
            }
            domains.formUnion(normalized.filter { $0 != "localhost" })
        }
        return BlocklistParseResult(domains: domains.sorted(), rejectedLineNumbers: rejected)
    }

    /// Splits on CRLF, LF and CR, one break each (BUG-SUB-02). `components(separatedBy: .newlines)` splits the CR and the LF of a CRLF apart,
    /// which doubles every later line number.
    static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        var previousWasCR = false
        for character in text.unicodeScalars {
            if character == "\n" && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = character == "\r"
            if character == "\r" || character == "\n" || character == "\u{2028}" || character == "\u{2029}" || character == "\u{0B}"
                || character == "\u{0C}" || character == "\u{85}"
            {
                lines.append(current)
                current = ""
            } else {
                current.unicodeScalars.append(character)
            }
        }
        lines.append(current)
        return lines
    }

    public static func validateSubscriptionURL(_ value: String) throws -> URL {
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty, parts.user == nil,
            parts.password == nil, parts.fragment == nil, let url = parts.url
        else { throw PolicyError.invalid("List address must use HTTPS, without credentials or fragment") }
        return url
    }

    public static func rules(from result: BlocklistParseResult, groupID: String) -> [Rule] {
        result.domains.map { domain in
            var rule = Rule(
                id: "subscription-\(hex(SHA256.hash(data: Data("\(groupID)\0\(domain)".utf8))))", action: .deny, destination: Destination(.domain, domain))
            rule.groupID = groupID
            return rule
        }
    }

    /// Lowercase hex. `String(format:)` per byte took 6 seconds for a list of 150,000 names.
    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        func digit(_ value: UInt8) -> UInt8 { value + (value < 10 ? 0x30 : 0x57) }
        var text: [UInt8] = []
        text.reserveCapacity(64)
        for byte in bytes {
            text.append(digit(byte >> 4))
            text.append(digit(byte & 15))
        }
        return String(decoding: text, as: UTF8.self)
    }

    private static func validDomain(_ domain: String) -> Bool {
        // Already lowercase ACE from `HostnameNormalizer`; underscores are not accepted in list entries (our own choice).
        !domain.isEmpty && IPAddress(domain) == nil && !domain.contains("_")
    }
}

public enum RuleImportStrategy: String, Codable { case retainExisting, preferImported, replaceGroup }

public enum RuleImporter {
    /// Equivalence is our canonical rule schema excluding ID, enabled state and group assignment.
    public static func merge(_ imported: [Rule], into policy: Policy, groupID: String, strategy: RuleImportStrategy) throws -> Policy {
        guard policy.groups?.contains(where: { $0.id == groupID }) == true else { throw PolicyError.invalid("Import target group does not exist") }
        var result = policy
        var incoming = imported
        for index in incoming.indices {
            incoming[index].groupID = groupID
            try VendorValueLimits.validateImported(incoming[index])
        }
        // Validate duplicate IDs and malformed input before merging, even when skipped as equivalent.
        _ = try PolicyValidator.validate(Policy(rules: incoming, groups: policy.groups ?? []))
        if strategy == .replaceGroup { result.rules.removeAll { $0.groupID == groupID } }
        // Index the group's rules by equivalence key once. Removed rules leave a nil slot so later positions stay valid and order is kept.
        var slots: [Rule?] = result.rules
        var slotsByKey: [Data: [Int]] = [:]
        for index in slots.indices {
            guard let existing = slots[index], existing.groupID == groupID else { continue }
            slotsByKey[try equivalenceKey(existing), default: []].append(index)
        }
        for rule in incoming {
            let signature = try equivalenceKey(rule)
            if let equivalent = slotsByKey[signature], !equivalent.isEmpty {
                if strategy == .retainExisting { continue }
                for index in equivalent { slots[index] = nil }
            }
            slotsByKey[signature] = [slots.count]
            slots.append(rule)
        }
        result.rules = slots.compactMap { $0 }
        _ = try PolicyValidator.validate(result)
        return result
    }
    private static func equivalenceKey(_ rule: Rule) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var object = try JSONSerialization.jsonObject(with: encoder.encode(rule)) as? [String: Any] ?? [:]
        object.removeValue(forKey: "id")
        object.removeValue(forKey: "enabled")
        object.removeValue(forKey: "groupID")
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
