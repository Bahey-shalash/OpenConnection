import Foundation

/// What a blocklist entry says besides its ID and its group: an unscoped deny of one name or address (`PolicyValidator` row 7).
struct ListEntry: Equatable, Sendable {
    /// The numbers are bits of `ListEntries.marks` and never leave the process.
    enum Kind: UInt8, CaseIterable, Sendable {
        case domain, host, ip, cidr

        init?(_ kind: DestinationKind) {
            switch kind {
            case .domain: self = .domain
            case .host: self = .host
            case .ip: self = .ip
            case .cidr: self = .cidr
            default: return nil
            }
        }
        init?(letter: UInt8) {
            guard let kind = Self.allCases.first(where: { $0.letter == letter }) else { return nil }
            self = kind
        }
        /// How a stored or sent list writes the kind.
        var letter: UInt8 {
            switch self {
            case .domain: UInt8(ascii: "d")
            case .host: UInt8(ascii: "h")
            case .ip: UInt8(ascii: "i")
            case .cidr: UInt8(ascii: "c")
            }
        }
        var destination: DestinationKind {
            switch self {
            case .domain: .domain
            case .host: .host
            case .ip: .ip
            case .cidr: .cidr
            }
        }
        var isName: Bool { self == .domain || self == .host }
    }
    /// `Rule.enabled`. A rule that does not say is on, and stays one that does not say.
    enum Switch: UInt8, CaseIterable, Sendable {
        case unsaid, on, off

        init(_ enabled: Bool?) { self = enabled.map { $0 ? .on : .off } ?? .unsaid }
        init?(letter: UInt8) {
            guard let found = Self.allCases.first(where: { $0.letter == letter }) else { return nil }
            self = found
        }
        var letter: UInt8 {
            switch self {
            case .unsaid: UInt8(ascii: "=")
            case .on: UInt8(ascii: "+")
            case .off: UInt8(ascii: "-")
            }
        }
        var enabled: Bool? {
            switch self {
            case .unsaid: nil
            case .on: true
            case .off: false
            }
        }
    }
    let kind: Kind
    let position: Switch
    let value: String

    init(kind: Kind, position: Switch, value: String) {
        self.kind = kind
        self.position = position
        self.value = value
    }
    /// Nil when `rule` says anything that `rule(id:groupID:)` would not give back.
    init?(_ rule: Rule) {
        guard rule.action == .deny, rule.priority == 0, rule.groupID != nil, !rule.hasDetails, let destination = rule.destination,
            destination.values == nil, let value = destination.value, let kind = Kind(destination.kind)
        else { return nil }
        self.init(kind: kind, position: Switch(rule.enabled), value: value)
    }
    func rule(id: String, groupID: String) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(kind.destination, value))
        rule.enabled = position.enabled
        rule.groupID = groupID
        return rule
    }

    /// Whether a value is one the matcher compares as it stands: a finished name, a single address or one network. Such an entry is valid
    /// whatever the policy around it, so a list of them is not checked again.
    static func isFinished(_ value: some Collection<UInt8>, _ kind: Kind) -> Bool {
        if kind.isName { return HostnameNormalizer.isPlainName(value) }
        guard value.count <= 64, value.allSatisfy({ $0 > 32 && $0 < 127 }) else { return false }
        return network(String(decoding: value, as: UTF8.self), kind) != nil
    }
    /// The network an address entry stands for.
    static func network(_ value: String, _ kind: Kind) -> (address: IPAddress, prefix: Int)? {
        switch kind {
        case .ip: return IPAddress(value).map { ($0, $0.bytes.count * 8) }
        case .cidr:
            // `PolicyValidator`'s own test: the address before the slash lies in the network.
            guard let base = value.split(separator: "/").first.map(String.init), let address = IPAddress(base), address.belongs(to: value),
                let prefix = value.split(separator: "/").last.flatMap({ Int($0) })
            else { return nil }
            return IPAddress.network(base, prefix: prefix)
        case .domain, .host: return nil
        }
    }
    /// Whether an ID can stand in a line of text. Any other, and a very long one, belongs to a rule that is kept whole.
    static func isPlainID(_ id: some Collection<UInt8>) -> Bool {
        !id.isEmpty && id.count <= PolicyValidator.maximumIDBytes && id.allSatisfy { $0 > 32 && $0 < 127 }
    }
}
