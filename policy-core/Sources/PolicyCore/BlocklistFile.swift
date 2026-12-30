import CryptoKit
import Foundation

/// The bytes of one large blocklist on disk: one line per rule, so a list of hundreds of thousands of names is written and read without
/// the JSON of a rule for each. A list entry is an unscoped deny of one name or address (`PolicyValidator` row 7), so its line holds
/// what differs: whether it is switched on, its ID, the kind and the value. A rule that says anything more is kept whole, as JSON on
/// its line, so that nothing is ever lost.
enum BlocklistFile {
    static let format = "OpenConnection.Blocklist"
    static let version = 1

    // MARK: lines

    /// The lines of `rules`, which all belong to one group. The same rules always give the same bytes.
    static func encode(_ rules: RuleList) throws -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(rules.count * 42)
        for segment in rules.segments {
            switch segment {
            case .rules(let rules): for rule in rules { try add(rule, to: &bytes) }
            case .entries(let entries):
                for index in 0..<entries.count {
                    bytes.append(entries.position(at: index).letter)
                    bytes.append(contentsOf: entries.id(at: index).utf8)
                    bytes.append(tab)
                    bytes.append(entries.kind(at: index).letter)
                    entries.withValue(at: index) { bytes.append(contentsOf: $0) }
                    bytes.append(newline)
                }
            }
        }
        return Data(bytes)
    }
    private static func add(_ rule: Rule, to bytes: inout [UInt8]) throws {
        if let entry = ListEntry(rule), !breaksLine(rule.id), !breaksLine(entry.value) {
            bytes.append(entry.position.letter)
            bytes.append(contentsOf: rule.id.utf8)
            bytes.append(tab)
            bytes.append(entry.kind.letter)
            bytes.append(contentsOf: entry.value.utf8)
        } else {
            bytes.append(UInt8(ascii: "{"))
            bytes.append(contentsOf: try encoder.encode(rule))
        }
        bytes.append(newline)
    }
    private static func breaksLine(_ text: String) -> Bool { text.utf8.contains { $0 == tab || $0 == newline } }

    static func decode(_ data: Data, groupID: String) throws -> RuleList {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var assembly = RuleList.Assembly(groupID: groupID)
        try data.withUnsafeBytes { bytes in
            let lines = bytes.count { $0 == newline }
            // A line of a list has 18 bytes besides the value.
            assembly.reserve(lines, bytes: max(0, bytes.count - 18 * lines))
            // Line by line: an array of all of them would take megabytes that the list itself does not need.
            var rest = bytes[...]
            while !rest.isEmpty {
                let line = rest.prefix { $0 != newline }
                rest = rest[line.endIndex...].dropFirst()
                guard let mark = line.first else { continue }
                let body = line.dropFirst()
                if mark == UInt8(ascii: "{") {
                    assembly.add(try decoder.decode(Rule.self, from: Data(body)))
                    continue
                }
                guard let end = body.firstIndex(of: tab), body.index(after: end) < body.endIndex, let position = ListEntry.Switch(letter: mark),
                    let kind = ListEntry.Kind(letter: body[body.index(after: end)])
                else { throw ConfigurationStoreError.malformedEnvelope }
                let id = body[..<end]
                let value = body[body.index(end, offsetBy: 2)...]
                guard String(validating: id, as: UTF8.self) != nil, String(validating: value, as: UTF8.self) != nil else {
                    throw ConfigurationStoreError.malformedEnvelope
                }
                assembly.add(kind, position, id: id, value: value)
            }
        }
        return assembly.finish()
    }

    private static let tab = UInt8(ascii: "\t")
    private static let newline = UInt8(ascii: "\n")
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    // MARK: sealing

    private static func authenticated(_ keyIdentifier: String) -> Data { Data("\(format)\u{0}\(version)\u{0}\(keyIdentifier)".utf8) }

    /// The file name of a list: a keyed digest of its bytes. The same list under the same key is the same file, so an unchanged list is
    /// recognised without reading it back, and the name does not give away which published list it is.
    static func name(of plaintext: Data, key: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: plaintext, using: key).map { String(format: "%02x", $0) }.joined() + ".list"
    }
    static func seal(_ plaintext: Data, keyIdentifier: String, key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(plaintext, using: key, authenticating: authenticated(keyIdentifier)).combined else {
            throw ConfigurationStoreError.malformedEnvelope
        }
        return combined
    }
    static func open(_ sealed: Data, keyIdentifier: String, key: SymmetricKey) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key, authenticating: authenticated(keyIdentifier))
    }
}
