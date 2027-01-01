import Foundation
import Network
import PolicyCore

/// One probe of every kind that the rules could answer differently, and the rules that match one of those.
extension TemporaryVerdictRanking {
    /// Two probes are of one kind when the rules that match them say the same in everything but the place they name. `byName` keeps every name,
    /// for the lists, which may leave one name out and not the next.
    func narrowed(_ probes: [Probe], _ others: [Rule], about verdict: Rule, byName: Bool) -> (probes: [Probe], rules: [Rule]) {
        var index = Places(others)
        var sorted = Kinds()
        var seen: Set<ProbeKind> = []
        var asked: [Probe] = []
        var matching: Set<Int> = []
        for probe in probes {
            let name = probe.host.map(Self.normalized)
            let found = index.rules(at: name, probe.address, in: others).filter { applies(others[$0], to: probe) }
            let about = verdict.destination.map { Self.covers($0, name, probe.address) } ?? true
            var kind = ProbeKind(probe, about: about, rules: Set(found.map { sorted.number(of: $0, in: others) }))
            if byName || index.special { (kind.name, kind.address) = (name, probe.address) } else if name == nil { kind.address = probe.address }
            guard seen.insert(kind).inserted else { continue }
            asked.append(probe)
            matching.formUnion(found)
        }
        return (
            asked,
            matching.sorted().map { index in
                var rule = others[index]
                rule.lifetime = nil
                return rule
            }
        )
    }
    /// The rules by the place they name, so that a probe looks only at those that can be about it.
    private struct Places {
        private var names: [String: [Int]] = [:]
        private var addresses: [Data: [Int]] = [:]
        private var general: [Int] = []
        private var parsed: [String: Data] = [:]
        /// Some rule covers a range or a kind of place.
        private(set) var special = false
        init(_ rules: [Rule]) {
            for (index, rule) in rules.enumerated() {
                switch rule.destination?.kind {
                case .host?, .domain?:
                    for name in rule.destination?.allValues ?? [] { names[TemporaryVerdictRanking.normalized(name), default: []].append(index) }
                case .ip?: for address in rule.destination?.allValues ?? [] { addresses[TemporaryVerdictRanking.bytes(address), default: []].append(index) }
                case nil, .any?: general.append(index)
                default:
                    general.append(index)
                    special = true
                }
            }
        }
        mutating func rules(at name: String?, _ address: String, in all: [Rule]) -> [Int] {
            var found = general
            if !addresses.isEmpty {
                let bytes = parsed[address] ?? TemporaryVerdictRanking.bytes(address)
                parsed[address] = bytes
                found += addresses[bytes] ?? []
            }
            var suffix = name.map { Substring($0) }
            while let next = suffix {
                found += (names[String(next)] ?? []).filter { all[$0].destination?.kind == .domain || next.utf8.count == name?.utf8.count }
                suffix = next.firstIndex(of: ".").map { next[next.index(after: $0)...] }
            }
            return found
        }
    }
    /// Everything of a probe that an answer can depend on, with the rules that match it told apart only by what they say.
    private struct ProbeKind: Hashable {
        var path: String
        var via: String?
        var user: UInt32
        var direction: Direction
        var transport: Transport
        var protocolNumber: UInt32?
        var about: Bool
        var bare: Set<String>
        var rules: Set<Int>
        var name: String?
        var address: String?
        init(_ probe: Probe, about: Bool, rules: Set<Int>) {
            (path, via, user, direction, transport) = (probe.path, probe.via, probe.user, probe.direction, probe.transport)
            (protocolNumber, self.about, self.rules, bare) = (probe.protocolNumber, about, rules, probe.bare)
        }
    }
    /// Numbers what rules say, whatever place they say it about. Only how deep a name is counts for the ranking.
    private struct Kinds {
        private struct Outline: Hashable {
            var action: Action
            var priority: Int?
            var kind: DestinationKind?
            var labels: Int
        }
        private var said: [Outline: [(rule: Rule, number: Int)]] = [:]
        private var numbers: [Int: Int] = [:]
        private var count = 0
        mutating func number(of index: Int, in rules: [Rule]) -> Int {
            if let known = numbers[index] { return known }
            var rule = rules[index]
            let labels = rule.destination?.value?.utf8.count { $0 == UInt8(ascii: ".") } ?? 0
            let outline = Outline(action: rule.action, priority: rule.priority, kind: rule.destination?.kind, labels: labels)
            (rule.id, rule.destination, rule.notes, rule.lifetime) = ("", nil, nil, nil)
            let number = said[outline]?.first { $0.rule == rule }?.number ?? count
            if number == count {
                said[outline, default: []].append((rule, number))
                count += 1
            }
            numbers[index] = number
            return number
        }
    }
    static func normalized(_ name: String) -> String { HostnameNormalizer.aceName(name, trailingDot: .stripOne) ?? name.lowercased() }
    /// An address however it is written. One that carries an IPv4 address is that address, as the engine reads it.
    static func bytes(_ address: String) -> Data {
        if let four = IPv4Address(address) { return four.rawValue }
        guard let six = IPv6Address(address) else { return Data() }
        return six.isIPv4Mapped ? Data(six.rawValue.suffix(4)) : six.rawValue
    }
    static func covers(_ destination: Destination, _ name: String?, _ address: String) -> Bool {
        let value = destination.value ?? ""
        switch destination.kind {
        case .host: return name == normalized(value)
        case .domain: return name.map { $0 == normalized(value) || $0.hasSuffix("." + normalized(value)) } ?? false
        case .ip: return bytes(value) == bytes(address)
        default: return true
        }
    }
    /// Whether everything of the rule but its destination and its program matches the probe.
    private func applies(_ rule: Rule, to probe: Probe) -> Bool {
        var number = probe.protocolNumber
        if number == nil, rule.protocolNumber != nil {
            number = [Transport.tcp: 6, .udp: 17, .icmp: 1][probe.transport]
        }
        return (rule.userID == nil || rule.userID == probe.user) && (rule.direction == nil || rule.direction == probe.direction)
            && (rule.profileID == nil || rule.profileID == profileID) && (rule.transport == nil || rule.transport == probe.transport)
            && (rule.protocolNumber == nil || rule.protocolNumber == number)
            && (rule.ports.map { ranges in probe.port.map { port in ranges.contains { $0.lower <= port && port <= $0.upper } } ?? false } ?? true)
            // With one program the rules are those that can name it already.
            && (work.identities.count == 1 || rule.process.map { Self.couldName($0, identity(probe.path)) } ?? true)
            && (rule.helper.map { pattern in probe.via.map { Self.couldName(pattern, identity($0)) } ?? false } ?? true)
    }
}
