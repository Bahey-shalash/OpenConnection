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
    static func encode(_ rules: some Collection<Rule>) throws -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(rules.count * 110)
        for rule in rules {
            if let entry = Entry(rule) {
                bytes.append(entry.mark)
                bytes.append(contentsOf: rule.id.utf8)
                bytes.append(tab)
                bytes.append(entry.kind)
                bytes.append(contentsOf: entry.value.utf8)
            } else {
                bytes.append(UInt8(ascii: "{"))
                bytes.append(contentsOf: try encoder.encode(rule))
            }
            bytes.append(newline)
        }
        return Data(bytes)
    }

    static func decode(_ data: Data, groupID: String) throws -> [Rule] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try data.split(separator: newline).map { line in
            guard let mark = line.first else { throw ConfigurationStoreError.malformedEnvelope }
            let body = line.dropFirst()
            if mark == UInt8(ascii: "{") { return try decoder.decode(Rule.self, from: Data(body)) }
            guard let end = body.firstIndex(of: tab), body.index(after: end) < body.endIndex, let id = String(bytes: body[..<end], encoding: .utf8),
                let value = String(bytes: body[body.index(end, offsetBy: 2)...], encoding: .utf8)
            else { throw ConfigurationStoreError.malformedEnvelope }
            var rule = Rule(id: id, action: .deny, destination: Destination(try Entry.kind(body[body.index(after: end)]), value))
            rule.enabled = try Entry.enabled(mark)
            rule.groupID = groupID
            return rule
        }
    }

    private static let tab = UInt8(ascii: "\t")
    private static let newline = UInt8(ascii: "\n")
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// What a rule's short line says besides its ID, or nil when the rule needs its whole JSON.
    private struct Entry {
        let mark: UInt8
        let kind: UInt8
        let value: String

        static func enabled(_ mark: UInt8) throws -> Bool? {
            switch mark {
            case UInt8(ascii: "="): nil
            case UInt8(ascii: "+"): true
            case UInt8(ascii: "-"): false
            default: throw ConfigurationStoreError.malformedEnvelope
            }
        }
        static func kind(_ letter: UInt8) throws -> DestinationKind {
            switch letter {
            case UInt8(ascii: "d"): .domain
            case UInt8(ascii: "h"): .host
            case UInt8(ascii: "i"): .ip
            case UInt8(ascii: "c"): .cidr
            default: throw ConfigurationStoreError.malformedEnvelope
            }
        }

        init?(_ rule: Rule) {
            // Every property of `Rule` is either written on the line or must have the value `decode` gives it.
            guard rule.action == .deny, rule.priority == 0, rule.groupID != nil, let destination = rule.destination, destination.values == nil,
                let value = destination.value, rule.profileID == nil, rule.process == nil, rule.helper == nil, rule.userID == nil, rule.direction == nil,
                rule.transport == nil, rule.protocolNumber == nil, rule.notes == nil, rule.requiresLocalIdentityBaseline == nil, rule.ports == nil,
                rule.lifetime == nil, rule.hideFromMonitor == nil, rule.notify == nil, rule.playSound == nil, rule.presentation == nil,
                rule.isApproved == nil, rule.bpfTarget == nil, rule.notificationCondition == nil,
                !Self.breaksLine(rule.id), !Self.breaksLine(value)
            else { return nil }
            switch destination.kind {
            case .domain: kind = UInt8(ascii: "d")
            case .host: kind = UInt8(ascii: "h")
            case .ip: kind = UInt8(ascii: "i")
            case .cidr: kind = UInt8(ascii: "c")
            default: return nil
            }
            mark = rule.enabled.map { $0 ? UInt8(ascii: "+") : UInt8(ascii: "-") } ?? UInt8(ascii: "=")
            self.value = value
        }
        private static func breaksLine(_ text: String) -> Bool { text.utf8.contains { $0 == 9 || $0 == 10 } }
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
