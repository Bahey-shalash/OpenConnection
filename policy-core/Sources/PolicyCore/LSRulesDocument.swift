import Foundation
import Darwin

// MARK: - Errors, findings and reports

/// One validation problem, located by a JSON-path-like string such as `rules[2].remote-hosts[0]`.
public struct LSRulesIssue: Equatable, Codable, Sendable, CustomStringConvertible {
    public var path: String
    public var message: String
    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

public enum LSRulesError: Error, CustomStringConvertible, Sendable {
    /// The bytes are not strict JSON.
    case syntax(String)
    /// The JSON is well formed but violates the documented `.lsrules` format or this model's limits.
    case invalid([LSRulesIssue])
    /// `failOnLoss` was requested and information could not be carried across.
    case lossy([LSRulesFinding])
    public var description: String {
        switch self {
        case .syntax(let message): message
        case .invalid(let issues):
            "Invalid .lsrules input (\(issues.count) problem\(issues.count == 1 ? "" : "s")):\n" + issues.map { "  - \($0)" }.joined(separator: "\n")
        case .lossy(let findings): "Information would be lost (\(findings.count)):\n" + findings.map { "  - \($0)" }.joined(separator: "\n")
        }
    }
}

/// An item of the import or export report. `isLoss` findings mean information in the source could not be
/// represented in the destination; the others record syntax accepted beyond the documentation, canonical rewriting or hints.
public struct LSRulesFinding: Equatable, Codable, Sendable, CustomStringConvertible {
    public enum Kind: String, Codable, Sendable {
        /// A key the documentation does not list; ignored (only when unknown keys are not rejected).
        case unknownKey
        /// A documented field or value the PolicyCore model cannot represent (the rule is skipped on import).
        case unsupported
        /// Export: a model field with no `.lsrules` key was dropped; the rule itself was still exported.
        case lossy
        /// Export: the whole rule was left out because exporting it would change what it matches.
        case omittedRule
        /// A value was rewritten to the canonical form (case, ordering, range merging, CIDR to range).
        case normalized
        /// Accepted syntax that the documentation does not describe (for example CIDR notation).
        case extensionSyntax
        /// A repeated rule or list entry was dropped.
        case duplicate
        /// A semantic hint that does not change the result.
        case note
    }
    public var kind: Kind
    public var path: String
    public var key: String?
    public var message: String
    public var ruleSkipped: Bool
    public init(kind: Kind, path: String, key: String? = nil, message: String, ruleSkipped: Bool = false) {
        self.kind = kind
        self.path = path
        self.key = key
        self.message = message
        self.ruleSkipped = ruleSkipped
    }
    public var isLoss: Bool { [.unknownKey, .unsupported, .lossy, .omittedRule].contains(kind) }
    public var description: String { "[\(kind.rawValue)] \(path): \(message)" }
}

public struct LSRulesImportReport: Equatable, Codable, Sendable {
    public var findings: [LSRulesFinding]
    /// Rules described by the file: entries of `rules` plus entries of the `denied-remote-*` lists.
    public var sourceRuleCount: Int
    public var importedRuleCount: Int
    public var skippedRuleCount: Int
    public var hasLoss: Bool { findings.contains { $0.isLoss } }
    public var lossFindings: [LSRulesFinding] { findings.filter(\.isLoss) }
}

public struct LSRulesExportReport: Equatable, Codable, Sendable {
    public var findings: [LSRulesFinding]
    public var exportedRuleCount: Int
    public var omittedRuleCount: Int
    public var hasLoss: Bool { findings.contains { $0.isLoss } }
    public var lossFindings: [LSRulesFinding] { findings.filter(\.isLoss) }
}

// MARK: - Typed document

public enum LSRulesProcess: Equatable, Sendable {
    case any
    /// An absolute executable path, or a Code ID prefixed with `identifier.`.
    case identifier(String)
}

public enum LSRulesRemote: Equatable, Sendable {
    case any, localNet, multicast, broadcast, bonjour
    /// Berkeley Packet Filter. Documented, but PolicyCore has no destination kind for it.
    case bpf
    /// Canonical (lowercase, no trailing dot, sorted, unique) names.
    case hosts([String])
    case domains([String])
    /// Canonical inclusive intervals: `address` or `low-high`, merged and ordered.
    case addresses([String])
}

public enum LSRulesPriority: String, Equatable, Sendable { case regular, high }

public struct LSRulesPortRange: Equatable, Sendable {
    public var lower: UInt16
    public var upper: UInt16
    public init(_ lower: UInt16, _ upper: UInt16? = nil) {
        self.lower = lower
        self.upper = upper ?? lower
    }
}

/// One entry of the `rules` array after strict validation. Defaults documented by the format are applied
/// (direction outgoing, action ask, priority regular, enabled), so equal meaning gives an equal value.
public struct LSRulesRule: Equatable, Sendable {
    public var process: LSRulesProcess
    public var via: String?
    public var remote: LSRulesRemote
    public var direction: Direction
    public var action: Action
    public var priority: LSRulesPriority
    public var disabled: Bool
    /// nil means "any" (the documented default).
    public var ports: [LSRulesPortRange]?
    /// IP protocol number 1...255; nil means any protocol.
    public var protocolNumber: UInt8?
    public var notes: String?
    public init(
        process: LSRulesProcess = .any, via: String? = nil, remote: LSRulesRemote = .any, direction: Direction = .outgoing, action: Action = .ask,
        priority: LSRulesPriority = .regular, disabled: Bool = false, ports: [LSRulesPortRange]? = nil, protocolNumber: UInt8? = nil, notes: String? = nil
    ) {
        self.process = process
        self.via = via
        self.remote = remote
        self.direction = direction
        self.action = action
        self.priority = priority
        self.disabled = disabled
        self.ports = ports
        self.protocolNumber = protocolNumber
        self.notes = notes
    }
}

public struct LSRulesDocument: Equatable, Sendable {
    public var name: String?
    public var description: String?
    public var rules: [LSRulesRule]
    /// Canonical entries of the blocklist short form.
    public var deniedDomains: [String]
    public var deniedHosts: [String]
    public var deniedAddresses: [String]
    public var deniedNotes: String?
    public init(
        name: String? = nil, description: String? = nil, rules: [LSRulesRule] = [], deniedDomains: [String] = [], deniedHosts: [String] = [],
        deniedAddresses: [String] = [], deniedNotes: String? = nil
    ) {
        self.name = name
        self.description = description
        self.rules = rules
        self.deniedDomains = deniedDomains
        self.deniedHosts = deniedHosts
        self.deniedAddresses = deniedAddresses
        self.deniedNotes = deniedNotes
    }
}

// MARK: - Syntax helpers shared by importer and exporter

enum LSRulesSyntax {
    static let topLevelKeys: Set<String> = [
        "name", "description", "rules", "denied-remote-domains", "denied-remote-hosts", "denied-remote-addresses", "denied-remote-notes"
    ]
    static let ruleKeys: Set<String> = [
        "process", "via", "remote", "remote-hosts", "remote-domains", "remote-addresses", "direction", "action", "priority", "disabled", "ports", "protocol",
        "notes"
    ]
    static let keyOrder = [
        "name", "description", "rules", "denied-remote-domains", "denied-remote-hosts", "denied-remote-addresses", "denied-remote-notes",
        "process", "via", "remote", "remote-hosts", "remote-domains", "remote-addresses", "direction", "action", "priority", "disabled", "ports", "protocol",
        "notes"
    ]
    static let remoteKeys = ["remote", "remote-hosts", "remote-domains", "remote-addresses"]
    static let placeholder = "%REMOTE%"

    // Process specifications

    /// nil if valid, otherwise the reason. Accepts only absolute canonical paths and `identifier.TEAM/ID[/simulator]`.
    static func processProblem(_ value: String) -> String? {
        if value.hasPrefix("/") {
            guard ExecutableIdentifyingProperty.valid(value) else { return "not a valid absolute executable path" }
            let components = value.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return "path contains an empty, \".\" or \"..\" component" }
            return nil
        }
        if value.hasPrefix("identifier.") {
            return ExecutableIdentifyingProperty.valid(value) ? nil : "Code ID must look like identifier.TEAM/IDENTIFIER (optionally ending in /simulator)"
        }
        return "must be \"any\", an absolute executable path, or a Code ID starting with \"identifier.\""
    }

    // Hostnames

    /// Canonical form: lowercase ACE (punycode for internationalised names, spec row 10) with one trailing root dot
    /// removed (a clone choice, spec row 24: the vendor keeps the dot). nil when not an acceptable hostname. Underscores are kept, because
    /// vendor rules can hold them.
    static func canonicalHostname(_ raw: String) -> String? {
        guard let name = HostnameNormalizer.aceName(raw, trailingDot: .stripOne), IPAddress(name) == nil else { return nil }
        return name
    }

    // Addresses

    static func addressString(_ bytes: [UInt8]) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN) + 1)
        let family = bytes.count == 4 ? AF_INET : AF_INET6
        let ok = bytes.withUnsafeBytes { inet_ntop(family, $0.baseAddress, &buffer, socklen_t(buffer.count)) != nil }
        return ok ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
    }
    static func intervalString(_ interval: IPAddressSet.Interval) -> String {
        interval.low == interval.high ? addressString(interval.low) : addressString(interval.low) + "-" + addressString(interval.high)
    }
    /// The ranges of `set` as text. nil when one would be read as something else: `::/80` ends at an address that is also written as an IPv4 one.
    static func intervalStrings(_ set: IPAddressSet) -> [String]? {
        let strings = set.intervals.map(intervalString)
        return (try? IPAddressSet(strings))?.intervals == set.intervals ? strings : nil
    }
    /// IPv4 before IPv6, then by start and end address.
    static func intervalPrecedes(_ lhs: IPAddressSet.Interval, _ rhs: IPAddressSet.Interval) -> Bool {
        if lhs.low.count != rhs.low.count { return lhs.low.count < rhs.low.count }
        if lhs.low != rhs.low { return lhs.low.lexicographicallyPrecedes(rhs.low) }
        return lhs.high.lexicographicallyPrecedes(rhs.high)
    }
    /// Parses one address, inclusive `low-high` range, or (extension) CIDR block.
    static func parseSpecification(_ spec: String) throws -> IPAddressSet.Interval {
        let text = spec.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { throw PolicyError.invalid("empty address entry") }
        // Hex digits, dots, colons, dash and slash only: rejects non-ASCII digits and IPv6 zone IDs ("%en0"), which would otherwise lose their scope silently.
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isASCIIHexDigit || ".:-/ ".unicodeScalars.contains($0)) }) else {
            throw PolicyError.invalid("\"\(text)\" contains characters that are not part of an address, range or prefix")
        }
        if text.contains("/") {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, IPAddress(String(parts[0])) != nil else {
                throw PolicyError.invalid("\"\(text)\" is not an address with a prefix length")
            }
            guard !parts[1].isEmpty, parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber), let declared = Int(parts[1]),
                let (base, prefix) = IPAddress.network(String(parts[0]), prefix: declared), prefix <= base.bytes.count * 8
            else {
                throw PolicyError.invalid("prefix length in \"\(text)\" is outside 0...\(IPAddress(String(parts[0]))!.bytes.count * 8)")
            }
        } else if text.contains("-") {
            let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let low = IPAddress(parts[0]), let high = IPAddress(parts[1]) else {
                throw PolicyError.invalid("\"\(text)\" is not two addresses separated by a dash")
            }
            guard low.bytes.count == high.bytes.count else { throw PolicyError.invalid("range \"\(text)\" mixes IPv4 and IPv6") }
            guard !high.bytes.lexicographicallyPrecedes(low.bytes) else { throw PolicyError.invalid("range \"\(text)\" ends before it starts") }
        } else if IPAddress(text) == nil {
            throw PolicyError.invalid("\"\(text)\" is not an IPv4 or IPv6 address")
        }
        return try IPAddressSet([text]).intervals[0]
    }

    // Ports

    static func parsePorts(_ text: String) throws -> [LSRulesPortRange]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed == "any" { return nil }
        var ranges: [LSRulesPortRange] = []
        for item in trimmed.split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = item.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(bounds.count) else {
                throw PolicyError.invalid("\"\(item.trimmingCharacters(in: .whitespaces))\" is not a port or port range")
            }
            let numbers = try bounds.map { part -> UInt16 in
                guard !part.isEmpty, part.utf8.count <= 5, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt16(part) else {
                    throw PolicyError.invalid("\"\(part)\" is not a port number in 0...65535")
                }
                return number
            }
            guard numbers[0] <= numbers[numbers.count - 1] else {
                throw PolicyError.invalid("port range \"\(item.trimmingCharacters(in: .whitespaces))\" ends before it starts")
            }
            ranges.append(LSRulesPortRange(numbers[0], numbers[numbers.count - 1]))
        }
        return merge(ranges)
    }
    static func merge(_ ranges: [LSRulesPortRange]) -> [LSRulesPortRange] {
        var merged: [LSRulesPortRange] = []
        for range in ranges.sorted(by: { ($0.lower, $0.upper) < ($1.lower, $1.upper) }) {
            if let last = merged.last, UInt32(range.lower) <= UInt32(last.upper) + 1 {
                merged[merged.count - 1].upper = max(last.upper, range.upper)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
    static func portsString(_ ranges: [LSRulesPortRange]) -> String {
        merge(ranges).map { $0.lower == $0.upper ? String($0.lower) : "\($0.lower)-\($0.upper)" }.joined(separator: ", ")
    }

    // Protocols

    static func parseProtocol(_ text: String) throws -> UInt8 {
        let value = text.trimmingCharacters(in: .whitespaces)
        let number: UInt8
        if !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let parsed = UInt8(value) else {
                throw PolicyError.invalid(
                    "protocol number \"\(value)\" is outside 0...255 (the vendor would store a protocol above 255 as any protocol, so it is "
                        + "rejected instead of silently widened)"
                )
            }
            number = parsed
        } else if let named = LSRulesProtocolTable.numbersByName[value.lowercased()] {
            number = named
        } else if value.lowercased() == "ip" {
            number = 0
        } else {
            throw PolicyError.invalid("\"\(value)\" is neither a protocol number nor a protocol name from /etc/protocols")
        }
        guard number != 0 else { throw PolicyError.invalid("protocol 0 stands for any protocol in the recovered comparator; omit the key instead") }
        return number
    }
    static func protocolString(_ number: UInt8) -> String { LSRulesProtocolTable.name(for: number) ?? String(number) }
}

// MARK: - JSON conversion

extension LSRulesDocument {
    /// Deterministic documented JSON for this document. Defaults are written out only where that helps a reader:
    /// direction and action always, priority only when high, disabled only when true.
    public func jsonValue() -> JSONValue {
        var top: [String: JSONValue] = [:]
        if let name { top["name"] = .string(name) }
        if let description { top["description"] = .string(description) }
        let hasShortForm = !deniedDomains.isEmpty || !deniedHosts.isEmpty || !deniedAddresses.isEmpty
        if !rules.isEmpty || !hasShortForm { top["rules"] = .array(rules.map { $0.jsonValue() }) }
        if !deniedDomains.isEmpty { top["denied-remote-domains"] = .array(deniedDomains.map { .string($0) }) }
        if !deniedHosts.isEmpty { top["denied-remote-hosts"] = .array(deniedHosts.map { .string($0) }) }
        if !deniedAddresses.isEmpty { top["denied-remote-addresses"] = .array(deniedAddresses.map { .string($0) }) }
        if let deniedNotes { top["denied-remote-notes"] = .string(deniedNotes) }
        return .object(top)
    }
    public func serialized() -> Data { Data((jsonValue().serialized(keyOrder: LSRulesSyntax.keyOrder) + "\n").utf8) }
}

extension LSRulesRule {
    func jsonValue() -> JSONValue {
        var object: [String: JSONValue] = [:]
        switch process {
        case .any: object["process"] = .string("any")
        case .identifier(let value): object["process"] = .string(value)
        }
        if let via { object["via"] = .string(via) }
        func names(_ list: [String]) -> JSONValue { list.count == 1 ? .string(list[0]) : .array(list.map { .string($0) }) }
        switch remote {
        case .any: object["remote"] = .string("any")
        case .localNet: object["remote"] = .string("local-net")
        case .multicast: object["remote"] = .string("multicast")
        case .broadcast: object["remote"] = .string("broadcast")
        case .bonjour: object["remote"] = .string("bonjour")
        case .bpf: object["remote"] = .string("bpf")
        case .hosts(let list): object["remote-hosts"] = names(list)
        case .domains(let list): object["remote-domains"] = names(list)
        case .addresses(let list): object["remote-addresses"] = .string(list.joined(separator: ", "))
        }
        object["direction"] = .string(direction.rawValue)
        object["action"] = .string(action.rawValue)
        if priority == .high { object["priority"] = .string("high") }
        if disabled { object["disabled"] = .bool(true) }
        if let ports { object["ports"] = .string(LSRulesSyntax.portsString(ports)) }
        if let protocolNumber { object["protocol"] = .string(LSRulesSyntax.protocolString(protocolNumber)) }
        if let notes { object["notes"] = .string(notes) }
        return .object(object)
    }
}
