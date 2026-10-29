import Foundation

/// Which rule makes a DNS name unresolvable (Pi-hole style blocking by the DNS proxy).
public struct DNSBlockDecision: Equatable, Sendable {
    public let ruleID: String
    /// The blocklist (or rule group) the rule belongs to; nil for an ungrouped rule.
    public let groupID: String?
    public init(ruleID: String, groupID: String?) {
        self.ruleID = ruleID
        self.groupID = groupID
    }
}

/// Decides whether the DNS proxy may answer a name itself instead of resolving it. Clone-only feature; the vendor product blocks the
/// connection after resolution. Built from an effective policy (profile already resolved, see `Configuration.policy(forProfile:)`
/// and the service's `ConfigurationProjection`), so a group switched off for the active profile is a disabled group here.
///
/// Conservative by design: a name is blocked only when the verdict cannot depend on anything the DNS query does not carry.
/// - A deny rule counts when it is enabled, its group is enabled, its destination is a domain or host, it is in effect (lifetime),
///   and it has no ports, transport, protocol number, helper, profile, and direction nil or outgoing. A process pattern counts only
///   when the querying process matches it; a user restriction only when the caller knows the user.
/// - Name matching is the engine's: a domain rule matches itself and everything below it on a label boundary, a host rule only the
///   exact name; names are lowercase ACE; entries a blocklist group disabled (`disabledDomains`, `disabledHosts`) are ignored by
///   reusing `PolicyEngine`'s own name list for the rule.
/// - Whitelist behaviour: if any enabled allow rule with a domain or host destination matches the name (whatever process, port or
///   transport it names), the name is not blocked here and the filter decides per connection.
/// - Ranking: a deny counts only when the engine's own ranking (`PolicyEngine.outranksForCertain`, and the blocklist gateway
///   `PolicyEngine.blocklistHitReplaces` for a blocklist entry) puts it above every allow or ask rule with an any destination, and
///   every ask rule for the name, that may apply to the query. Such a rule may apply unless the query shows it cannot (another
///   process or user, a lifetime that has ended); its ports, transport, helper and profile are unknown here, so they do not rule it out.
///   Allow and ask rules with an address destination (IP, CIDR, local network, multicast, broadcast, Bonjour) are not consulted:
///   they match by the address the answer would give, which the query does not carry (a documented exception to engine parity).
/// - Credit: when several deny rules block a name, the one credited is the one the engine credits: ordinary denies that no other
///   ordinary deny outranks for certain win, a blocklist host hit beats domain hits (the longest suffix first), a blocklist hit replaces
///   an ordinary winner when the gateway says so, and a tie goes to the first rule in list order (`PolicyEngine.evaluateFilter`).
/// Lookup is by dictionary over the name's label suffixes, so a list of hundreds of thousands of entries costs a few hash probes.
/// The ranking is computed once per rule when the matcher is built, so a query only checks whether the outranking rules apply.
public struct DNSBlockMatcher: Sendable {
    private struct Entry: Sendable {
        let id: String
        let groupID: String?
        let position: Int
        let process: IdentityPattern?
        let userID: UInt32?
        let lifetime: Lifetime?
        /// Indices into `overrides` of the rules this entry does not outrank for certain.
        let outrankedBy: [Int]
        let isBlocklist: Bool
        let isHost: Bool
    }
    /// What the gateway says for an ordinary deny: whether a blocklist hit of each kind replaces it.
    private struct GatewayReplacement: Sendable {
        let host: Bool
        let domain: Bool
    }
    /// An allow or ask rule that can outrank a deny: any destination, or (ask only) a host or domain listed in `askHosts`/`askDomains`.
    private struct Override: Sendable {
        let anyDestination: Bool
        let process: IdentityPattern?
        let userID: UInt32?
        let lifetime: Lifetime?
    }
    private var overrides: [Override] = []
    private var askHosts: [String: [Int]] = [:]
    private var askDomains: [String: [Int]] = [:]
    private var denyHosts: [String: [Entry]] = [:]
    private var denyDomains: [String: [Entry]] = [:]
    private var allowHosts: [String: [Lifetime?]] = [:]
    private var allowDomains: [String: [Lifetime?]] = [:]
    /// Ordinary deny entries by rule position: the positions of the other ordinary denies each outranks for certain.
    private var outranks: [Int: Set<Int>] = [:]
    private var gatewayReplacement: [Int: GatewayReplacement] = [:]
    /// Ordinary denies whose ranking against another failed; the engine answers Ask for them, so they never block.
    private var unrankable: Set<Int> = []
    private let trailingDot: HostnameNormalizer.TrailingDot
    /// Number of host and domain names that can block (after disabled entries are dropped).
    public private(set) var blockingNameCount = 0
    /// True when no rule can block anything, so callers can skip the lookup.
    public var isEmpty: Bool { blockingNameCount == 0 }

    /// Validates the policy as the engine does. Throws what `PolicyEngine.init` throws.
    public init(policy: Policy, options: PolicyEngine.Options = PolicyEngine.Options()) throws {
        self.init(engine: try PolicyEngine(policy: policy, options: options))
    }

    /// Reuses an engine the caller has already built (the service builds one per policy change).
    public init(engine: PolicyEngine) {
        trailingDot = engine.options.trailingDot
        let policy = engine.policy
        guard policy.filterEnabled != false else { return }
        let groups = Dictionary((policy.groups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func live(_ rule: Rule) -> Bool {
            rule.presentation == nil && rule.bpfTarget != true && rule.enabled != false && (rule.groupID.flatMap { groups[$0]?.enabled } ?? true)
        }
        // Allow and ask rules that the engine may rank above a deny for this name (see the type comment).
        var overrideRules: [Rule] = []
        for rule in policy.rules where rule.action != .deny && live(rule) && rule.direction != .incoming {
            let kind = rule.destination?.kind ?? .any
            let names = kind == .host || kind == .domain ? engine.effectiveDestinationNames(rule) : []
            guard kind == .any || (rule.action == .ask && !names.isEmpty) else { continue }
            let index = overrides.count
            overrides.append(Override(anyDestination: kind == .any, process: rule.process, userID: rule.userID, lifetime: rule.lifetime))
            overrideRules.append(rule)
            for name in names {
                if kind == .host { askHosts[name, default: []].append(index) } else { askDomains[name, default: []].append(index) }
            }
        }
        // Blocklist entries rank by kind only (the gateway), so their list is computed once per kind.
        var blocklistOutrankedBy: [DestinationKind: [Int]] = [:]
        func outrankedBy(_ rule: Rule) -> [Int] {
            guard !overrideRules.isEmpty else { return [] }
            let blocklist = rule.groupID.flatMap { groups[$0]?.isBlocklist } == true
            if blocklist, let kind = rule.destination?.kind, let known = blocklistOutrankedBy[kind] { return known }
            // An error in the ranking keeps the override (conservative: the name is then resolved).
            let result = overrideRules.indices.filter { index in
                blocklist
                    ? (try? engine.blocklistHitReplaces(overrideRules[index], entry: rule)) != true
                    : (try? engine.outranksForCertain(rule, overrideRules[index])) != true
            }
            if blocklist, let kind = rule.destination?.kind { blocklistOutrankedBy[kind] = result }
            return result
        }
        var ordinaryDenies: [Int: Rule] = [:]
        for (position, rule) in policy.rules.enumerated() {
            guard live(rule), let destination = rule.destination, destination.kind == .host || destination.kind == .domain else { continue }
            let names = engine.effectiveDestinationNames(rule)
            guard !names.isEmpty else { continue }
            switch rule.action {
            case .ask: continue
            case .allow:
                // Any allow that names the destination keeps the name resolvable, whatever else it restricts.
                for name in names {
                    if destination.kind == .host {
                        allowHosts[name, default: []].append(rule.lifetime)
                    } else {
                        allowDomains[name, default: []].append(rule.lifetime)
                    }
                }
            case .deny:
                guard rule.ports == nil, rule.transport == nil, rule.protocolNumber == nil, rule.helper == nil, rule.profileID == nil,
                    rule.direction == nil || rule.direction == .outgoing
                else { continue }
                let blocklist = rule.groupID.flatMap { groups[$0]?.isBlocklist } == true
                let entry = Entry(
                    id: rule.id, groupID: rule.groupID, position: position, process: rule.process, userID: rule.userID,
                    lifetime: rule.lifetime, outrankedBy: outrankedBy(rule), isBlocklist: blocklist, isHost: destination.kind == .host)
                if !blocklist {
                    guard let host = try? engine.blocklistHitReplaces(rule, entry: Self.standIn(.host)),
                        let domain = try? engine.blocklistHitReplaces(rule, entry: Self.standIn(.domain))
                    else { continue }
                    gatewayReplacement[position] = GatewayReplacement(host: host, domain: domain)
                    ordinaryDenies[position] = rule
                }
                for name in names {
                    if destination.kind == .host { denyHosts[name, default: []].append(entry) } else { denyDomains[name, default: []].append(entry) }
                }
                blockingNameCount += names.count
            }
        }
        // Ordinary denies that can apply to the same query: their names are equal or one is a label suffix of the other.
        func related(_ name: String) -> [Entry] {
            Self.suffixes(of: name).flatMap { (denyHosts[$0] ?? []) + (denyDomains[$0] ?? []) }.filter { !$0.isBlocklist }
        }
        for (position, rule) in ordinaryDenies {
            for name in engine.effectiveDestinationNames(rule) {
                for other in related(name) where other.position != position {
                    guard let otherRule = ordinaryDenies[other.position] else { continue }
                    do {
                        if try engine.outranksForCertain(rule, otherRule) { outranks[position, default: []].insert(other.position) }
                        if try engine.outranksForCertain(otherRule, rule) { outranks[other.position, default: []].insert(position) }
                    } catch {
                        unrankable.insert(position)
                        unrankable.insert(other.position)
                    }
                }
            }
        }
    }

    /// A blocklist entry of one kind, for asking the engine's gateway; it reads nothing but the destination kind.
    private static func standIn(_ kind: DestinationKind) -> Rule { Rule(id: "", action: .deny, destination: Destination(kind)) }

    /// The rule that blocks `name` for `process`, or nil when the name must be resolved normally.
    /// - Parameter name: the queried name without trailing dot (a trailing dot is significant, as in the engine).
    /// - Parameter process: the process behind the query, resolved by the trusted adapter; nil when unknown, so rules naming a process do not apply.
    /// - Parameter userID: the effective user of the query; nil when unknown, so user-restricted rules do not apply.
    /// - Parameter now, bootID, loginSessionID: the facts lifetimes are checked against, as for a flow. `now` is the caller's clock (the
    ///   service's); there is no default, so a lifetime is never judged on a wall clock nobody chose.
    public func decision(
        name: String, process: ProcessIdentity?, userID: UInt32? = nil, now: Date, bootID: String? = nil, loginSessionID: String? = nil
    ) -> DNSBlockDecision? {
        guard !isEmpty else { return nil }
        let normalized = HostnameNormalizer.aceName(name, trailingDot: trailingDot) ?? name.lowercased()
        let suffixes = Self.suffixes(of: normalized)
        if let allows = allowHosts[normalized], allows.contains(where: { Self.allowInEffect($0, process, now, bootID, loginSessionID) }) { return nil }
        for suffix in suffixes {
            if let allows = allowDomains[suffix], allows.contains(where: { Self.allowInEffect($0, process, now, bootID, loginSessionID) }) { return nil }
        }
        // Ask rules for this name; together with the any-destination rules they may outrank a deny.
        var askForName = askHosts[normalized] ?? []
        if !askDomains.isEmpty { for suffix in suffixes { askForName += askDomains[suffix] ?? [] } }
        func outranked(_ entry: Entry) -> Bool {
            entry.outrankedBy.contains { index in
                let override = overrides[index]
                return (override.anyDestination || askForName.contains(index)) && Self.overrideMayApply(override, process, userID, now, bootID, loginSessionID)
            }
        }
        // Every deny that applies and is not outranked by an allow or ask rule.
        var survivors: [Int: (entry: Entry, length: Int)] = [:]
        func consider(_ entries: [Entry]?, length: Int) {
            for entry in entries ?? [] where Self.denyApplies(entry, process, userID, now, bootID, loginSessionID) && !outranked(entry) {
                if let known = survivors[entry.position], known.length >= length { continue }
                survivors[entry.position] = (entry, length)
            }
        }
        consider(denyHosts[normalized], length: normalized.count)
        for suffix in suffixes { consider(denyDomains[suffix], length: suffix.count) }
        guard !survivors.isEmpty else { return nil }
        // Credit as the engine does (`PolicyEngine.evaluateFilter`): ordinary winners, the strongest blocklist hits, the gateway between
        // them, then the first rule in list order.
        let ordinary = survivors.values.filter { !$0.entry.isBlocklist && !unrankable.contains($0.entry.position) }.map(\.entry)
        let blocklist = survivors.values.filter(\.entry.isBlocklist)
        let strongest = blocklist.contains { $0.entry.isHost } ? blocklist.filter { $0.entry.isHost } : blocklist
        let longest = strongest.map(\.length).max() ?? 0
        let hits = strongest.filter { $0.entry.isHost || $0.length == longest }.map(\.entry)
        let winners = ordinary.filter { candidate in
            !ordinary.contains { other in other.position != candidate.position && outranks[other.position]?.contains(candidate.position) == true }
        }
        var credited: [Entry] = []
        if winners.isEmpty {
            credited = hits
        } else {
            for winner in winners {
                let replacing = hits.filter { hit in gatewayReplacement[winner.position].map { hit.isHost ? $0.host : $0.domain } ?? false }
                credited += replacing.isEmpty ? [winner] : replacing
            }
        }
        return credited.min { $0.position < $1.position }.map { DNSBlockDecision(ruleID: $0.id, groupID: $0.groupID) }
    }

    /// The name and its parents on label boundaries, longest first: "a.b.com" gives "a.b.com", "b.com", "com".
    static func suffixes(of name: String) -> [String] {
        var result = [name]
        var index = name.startIndex
        while let dot = name[index...].firstIndex(of: ".") {
            index = name.index(after: dot)
            if index < name.endIndex { result.append(String(name[index...])) }
        }
        return result
    }

    private static func denyApplies(_ entry: Entry, _ process: ProcessIdentity?, _ userID: UInt32?, _ now: Date, _ bootID: String?, _ session: String?) -> Bool
    {
        if let wanted = entry.userID, wanted != userID { return false }
        if let pattern = entry.process {
            guard let process, PolicyEngine.patternMatches(pattern, process, permitUnknownTrust: true, ignoreTrust: false) else { return false }
        }
        guard let lifetime = entry.lifetime else { return true }
        switch lifetime.kind {
        case .forever: return true
        case .once: return false  // consumed per flow by the engine; a DNS query cannot consume it
        case .untilDate: return lifetime.deadline.map { now <= $0 } ?? false
        case .untilProcessExit: return process?.instanceID != nil && lifetime.token == process?.instanceID
        case .untilLogout, .untilLogin: return session != nil && lifetime.token == session
        case .untilRestart: return bootID != nil && lifetime.token == bootID
        }
    }

    /// An allow or ask rule that may outrank a deny counts unless the query shows it cannot apply: another process or user, or a
    /// lifetime that has certainly ended. Trust is ignored as for an allow in the engine (conservative).
    private static func overrideMayApply(
        _ override: Override, _ process: ProcessIdentity?, _ userID: UInt32?, _ now: Date, _ bootID: String?,
        _ session: String?
    ) -> Bool {
        if let wanted = override.userID, let userID, wanted != userID { return false }
        if let pattern = override.process, let process, !PolicyEngine.patternMatches(pattern, process, permitUnknownTrust: true, ignoreTrust: true) {
            return false
        }
        return allowInEffect(override.lifetime, process, now, bootID, session)
    }

    /// An allow counts unless it has certainly ended; a token that cannot be checked counts (conservative).
    private static func allowInEffect(_ lifetime: Lifetime?, _ process: ProcessIdentity?, _ now: Date, _ bootID: String?, _ session: String?) -> Bool {
        guard let lifetime else { return true }
        switch lifetime.kind {
        case .forever, .once: return true
        case .untilDate: return lifetime.deadline.map { now <= $0 } ?? false
        case .untilProcessExit: return process?.instanceID.map { $0 == lifetime.token } ?? true
        case .untilLogout, .untilLogin: return session.map { $0 == lifetime.token } ?? true
        case .untilRestart: return bootID.map { $0 == lifetime.token } ?? true
        }
    }
}
