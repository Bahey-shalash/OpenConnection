import Foundation

public enum PolicyError: Error, CustomStringConvertible {
    case invalid(String)
    public var description: String {
        switch self {
        case .invalid(let message): message
        }
    }
}

/// A policy that passed `PolicyValidator`, with the indexes the matcher and the ranking read, built once (SRP-CORE-03).
/// `PolicyEngine` and `DNSBlockMatcher` are built from one, so both judge the same validated rules the same way.
public struct CompiledPolicy: Sendable {
    public let policy: Policy
    public let options: PolicyEngine.Options
    struct DisabledEntries: Sendable {
        var domains: Set<String>
        var hosts: Set<String>
        var ranges: Set<String>
    }
    let groups: [String: RuleGroup]
    /// Parsed address sets of list-valued IP destinations, keyed by rule ID.
    let addressSets: [String: IPAddressSet]
    /// Lowercase ACE host and domain values by rule ID, for the rules whose values are written another way (`names(of:)`).
    fileprivate let aceValues: [String: [String]]
    let disabledEntries: [String: DisabledEntries]
    /// Address rules of a blocklist group that has some of their values switched off (row 9, BUG-CORE-09): the remaining values as a set,
    /// or nil when every value is off. A value is off when its addresses lie inside one disabled range, however either is written.
    let enabledAddressValues: [String: IPAddressSet?]
    /// The names each blocklist leaves out, for the profile the policy was resolved for.
    let exceptions: ListExceptionIndex
    /// The built-in local-network set and the policy's additional ranges.
    let localNetwork: LocalNetwork
    let additionalBroadcast: IPAddressSet?
    /// The rules to look at for a flow. Its positions are indexes into `policy.rules`.
    let index: RuleIndex

    /// Makes what the first question would otherwise wait for: the tables of the long blocklists. For whoever builds a policy away from
    /// the thread that judges connections. An unchanged list has its table already.
    public func prepare() { index.prepare() }

    /// The host and domain values of a rule as lowercase ACE; none for another destination.
    func names(of rule: Rule) -> [String] { Self.names(of: rule, aceValues) }
    fileprivate static func names(of rule: Rule, _ aceValues: [String: [String]]) -> [String] {
        guard let destination = rule.destination, destination.kind == .host || destination.kind == .domain else { return [] }
        return aceValues[rule.id] ?? destination.allValues
    }
}

/// The rules a policy must keep before any flow is judged against it. Importers, subscriptions and the configuration call it
/// directly; `PolicyEngine(policy:)` and `DNSBlockMatcher(policy:)` call it on the way in, so they throw what it throws.
public enum PolicyValidator {
    private struct Indexes {
        var addressSets: [String: IPAddressSet] = [:]
        var aceValues: [String: [String]] = [:]
    }

    /// Checks every rule and group and builds the indexes. Errors name the first offending rule, shape checks before ranking checks.
    public static func validate(_ policy: Policy, options: PolicyEngine.Options = PolicyEngine.Options()) throws -> CompiledPolicy {
        var policy = policy
        policy.rules.pack()
        guard !policy.rules.hasRepeatedIDs else { throw PolicyError.invalid("Duplicate rule ID") }
        let groupList = policy.groups ?? []
        guard Set(groupList.map(\.id)).count == groupList.count else { throw PolicyError.invalid("Duplicate group ID") }
        let groups = Dictionary(uniqueKeysWithValues: groupList.map { ($0.id, $0) })
        var indexes = Indexes()
        for segment in policy.rules.segments {
            switch segment {
            case .rules(let rules): for rule in rules { try validateShape(rule, groups: groups, options: options, into: &indexes) }
            case .entries(let entries):
                // Everything else a rule is checked for holds for every packed entry (`ListEntry`).
                guard groups[entries.groupID] != nil else { throw PolicyError.invalid("Unknown group for \(entries.id(at: 0))") }
            }
        }
        try policy.rules.forEachIndividual { _, rule in
            guard Int32(exactly: rule.priority ?? 0) != nil else { throw PolicyError.invalid("Priority outside recovered Int32 domain for \(rule.id)") }
            try validateProtocol(rule)
            if rule.groupID.flatMap({ groups[$0]?.isBlocklist }) == true { try validateBlocklistEntry(rule) }
        }
        let disabled = try disabledEntries(groupList, options: options)
        return CompiledPolicy(
            policy: policy, options: options, groups: groups,
            addressSets: indexes.addressSets, aceValues: indexes.aceValues, disabledEntries: disabled,
            enabledAddressValues: enabledAddressValues(policy.rules, disabled: disabled),
            exceptions: try ListExceptionIndex(groupList, options: options),
            localNetwork: LocalNetwork(additional: try addressSet(policy.localNetworkAddresses, "local-network")),
            additionalBroadcast: try addressSet(policy.broadcastAddresses, "broadcast"),
            index: RuleIndex(policy.rules) { CompiledPolicy.names(of: $0, indexes.aceValues) })
    }

    /// Bytes of a rule ID. The product's own have at most 64; the statistics store cannot read one of more than 4,096 back.
    public static let maximumIDBytes = 256

    /// Refuses a rule of `rules` with a longer ID, except one that `stored` has already. For a change and an importer: `validate` leaves this
    /// out, because it also judges the stored configuration at every start, and an ID saved before this limit must not lock its owner out.
    public static func validateNewIDs(of rules: some Sequence<Rule>, besides stored: RuleList) throws {
        let long = RuleList(rules).individual.filter { $0.id.utf8.count > maximumIDBytes }
        guard !long.isEmpty else { return }
        let known = Set(stored.individual.map(\.id))
        guard long.allSatisfy({ known.contains($0.id) }) else { throw PolicyError.invalid("A rule ID has more than \(maximumIDBytes) bytes") }
    }

    /// Whether `destination` is one a rule may have: the check `validate` makes of a rule's destination, for an editor that asks before a
    /// rule exists. A list is one endpoint, so it is checked as a whole.
    public static func isValid(_ destination: Destination) -> Bool {
        var indexes = Indexes()
        let probe = Rule(id: "destination", action: .allow, destination: destination)
        return (try? validateDestination(destination, of: probe, options: PolicyEngine.Options(), into: &indexes)) != nil
    }

    /// Identity, group, ports, destination, executable patterns and lifetime of one rule.
    private static func validateShape(_ rule: Rule, groups: [String: RuleGroup], options: PolicyEngine.Options, into indexes: inout Indexes) throws {
        guard !rule.id.isEmpty else { throw PolicyError.invalid("Empty rule ID") }
        if let group = rule.groupID, groups[group] == nil { throw PolicyError.invalid("Unknown group for \(rule.id)") }
        if let ports = rule.ports, ports.isEmpty || ports.contains(where: { $0.lower > $0.upper }) {
            throw PolicyError.invalid("Invalid port range for \(rule.id)")
        }
        if let destination = rule.destination { try validateDestination(destination, of: rule, options: options, into: &indexes) }
        for pattern in [rule.process, rule.helper].compactMap({ $0 }) {
            let values = [pattern.path, pattern.codeIdentifier, pattern.teamIdentifier].compactMap { $0 }
            if let property = pattern.identifyingProperty {
                guard ExecutableIdentifyingProperty.valid(property), values.allSatisfy({ !$0.isEmpty }) else {
                    throw PolicyError.invalid("Invalid executable identifying property for \(rule.id)")
                }
            } else {
                guard values.allSatisfy({ !$0.isEmpty }), !values.isEmpty || pattern.requireTrustedSignature == true else {
                    throw PolicyError.invalid("Empty executable pattern for \(rule.id)")
                }
            }
        }
        if let lifetime = rule.lifetime {
            if lifetime.kind == .untilDate && lifetime.deadline == nil { throw PolicyError.invalid("Missing expiry for \(rule.id)") }
            if lifetime.kind.requiresToken && lifetime.token == nil {
                throw PolicyError.invalid("Missing lifetime token for \(rule.id)")
            }
        }
    }

    private static func validateDestination(_ destination: Destination, of rule: Rule, options: PolicyEngine.Options, into indexes: inout Indexes) throws {
        switch destination.kind {
        case .ip:
            if let values = destination.values {
                guard destination.value == nil, let set = try? IPAddressSet(values) else { throw PolicyError.invalid("Invalid IP address list for \(rule.id)") }
                indexes.addressSets[rule.id] = set
            } else {
                guard let value = destination.value, IPAddress(value) != nil else { throw PolicyError.invalid("Invalid IP for \(rule.id)") }
            }
        case .cidr:
            guard destination.values == nil, let value = destination.value, let address = value.split(separator: "/").first,
                let ip = IPAddress(String(address)), ip.belongs(to: value)
            else { throw PolicyError.invalid("Invalid CIDR for \(rule.id)") }
        case .host, .domain:
            let names = destination.allValues
            let ace = names.compactMap { HostnameNormalizer.aceName($0, trailingDot: options.trailingDot) }
            guard destination.value == nil || destination.values == nil, !names.isEmpty, ace.count == names.count else {
                throw PolicyError.invalid("Invalid hostname for \(rule.id)")
            }
            // Nearly every name is already in this form, and a blocklist has hundreds of thousands.
            if ace != names { indexes.aceValues[rule.id] = ace }
        default: break
        }
    }

    /// `transport` may be nil, a named transport, or `.other` with an explicit raw IP protocol number.
    /// A raw number is the transport's own number when both are given; 0 is the recovered "any protocol" value.
    private static func validateProtocol(_ rule: Rule) throws {
        if let number = rule.protocolNumber {
            guard (1...255).contains(number) else { throw PolicyError.invalid("IP protocol number outside 1...255 for \(rule.id)") }
            if let named = namedProtocolNumber(rule.transport), named != number {
                throw PolicyError.invalid("Transport and IP protocol number disagree for \(rule.id)")
            }
            if rule.transport == .other, [1, 6, 17].contains(number) {
                throw PolicyError.invalid("Use the named transport for protocol \(number) in \(rule.id)")
            }
        } else if rule.transport == .other {
            throw PolicyError.invalid("Raw protocol number is required for other transport; unsupported by this rule schema")
        }
    }
    static func namedProtocolNumber(_ transport: Transport?) -> UInt32? {
        switch transport {
        case .tcp: 6
        case .udp: 17
        case .icmp: 1
        default: nil
        }
    }

    /// Row 7: a blocklist entry is an unscoped deny of a host, domain or address, as the recovered blocklist tree represents it.
    private static func validateBlocklistEntry(_ rule: Rule) throws {
        guard rule.action == .deny, rule.presentation == nil, let kind = rule.destination?.kind, [.host, .domain, .ip, .cidr].contains(kind) else {
            throw PolicyError.invalid("Blocklist entries require deny and a host, domain or IP destination")
        }
        guard (rule.priority ?? 0) == 0, rule.process == nil, rule.helper == nil,
            rule.userID == nil, rule.direction == nil, rule.transport == nil, rule.protocolNumber == nil,
            rule.ports == nil, rule.profileID == nil,
            rule.lifetime == nil || rule.lifetime?.kind == .forever,
            rule.hideFromMonitor != true, rule.notify != true, rule.playSound != true
        else {
            throw PolicyError.invalid("Scoped or priority-bearing blocklist entries are not represented by the recovered blocklist tree")
        }
    }

    /// Row 9: the entries each blocklist group switches off, names as lowercase ACE and ranges as written.
    private static func disabledEntries(_ groups: [RuleGroup], options: PolicyEngine.Options) throws -> [String: CompiledPolicy.DisabledEntries] {
        func names(_ values: [String]?) -> Set<String> {
            Set((values ?? []).map { HostnameNormalizer.aceName($0, trailingDot: options.trailingDot) ?? $0.lowercased() })
        }
        var disabled: [String: CompiledPolicy.DisabledEntries] = [:]
        for group in groups where group.disabledDomains != nil || group.disabledHosts != nil || group.disabledIPRanges != nil {
            guard group.isBlocklist else { throw PolicyError.invalid("Disabled blocklist entries on non-blocklist group \(group.id)") }
            disabled[group.id] = CompiledPolicy.DisabledEntries(
                domains: names(group.disabledDomains), hosts: names(group.disabledHosts),
                ranges: Set((group.disabledIPRanges ?? []).map { $0.trimmingCharacters(in: .whitespaces) }))
        }
        return disabled
    }

    private static func enabledAddressValues(_ rules: RuleList, disabled: [String: CompiledPolicy.DisabledEntries]) -> [String: IPAddressSet?] {
        let ranges = disabled.filter { !$0.value.ranges.isEmpty }.mapValues { DisabledRanges($0.ranges) }
        guard !ranges.isEmpty else { return [:] }
        var result: [String: IPAddressSet?] = [:]
        for segment in rules.segments {
            switch segment {
            case .rules(let rules):
                for rule in rules {
                    guard let off = rule.groupID.flatMap({ ranges[$0] }), let destination = rule.destination,
                        destination.kind == .ip || destination.kind == .cidr
                    else { continue }
                    if let enabled = off.enabled(of: destination.allValues) { result[rule.id] = enabled }
                }
            case .entries(let entries):
                guard let off = ranges[entries.groupID] else { continue }
                for index in 0..<entries.count where !entries.kind(at: index).isName {
                    if let enabled = off.enabled(of: [entries.value(at: index)]) { result[entries.id(at: index)] = enabled }
                }
            }
        }
        return result
    }
    /// The ranges a blocklist group switches off.
    private struct DisabledRanges {
        let written: Set<String>
        let set: IPAddressSet?
        init(_ ranges: Set<String>) {
            written = ranges
            set = try? IPAddressSet(ranges.filter { (try? IPAddressSet([$0])) != nil }.sorted())
        }
        /// The addresses of `values` that stay on, `.some(nil)` for none, or nil when no value is switched off.
        func enabled(of values: [String]) -> IPAddressSet?? {
            let enabled = values.filter { value in
                if written.contains(value.trimmingCharacters(in: .whitespaces)) { return false }
                guard let set, let own = try? IPAddressSet([value]) else { return true }
                return !set.covers(own)
            }
            guard enabled.count != values.count else { return nil }
            return .some(enabled.isEmpty ? nil : try? IPAddressSet(enabled))
        }
    }

    private static func addressSet(_ specifications: [String]?, _ what: String) throws -> IPAddressSet? {
        guard let specifications, !specifications.isEmpty else { return nil }
        guard let set = try? IPAddressSet(specifications) else { throw PolicyError.invalid("Invalid \(what) address list") }
        return set
    }
}
