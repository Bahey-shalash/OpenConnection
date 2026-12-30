import Foundation

/// Which rule makes a DNS name unresolvable (Pi-hole style blocking by the DNS proxy).
public struct DNSBlockDecision: Equatable, Sendable {
    public let ruleID: String
    /// The blocklist (or rule group) the rule belongs to; nil for an ungrouped rule.
    public let groupID: String?
    /// The name behind the asked one (CNAME) the rule matched; nil when it matched the asked name itself.
    public let alias: String?
    public init(ruleID: String, groupID: String?, alias: String? = nil) {
        self.ruleID = ruleID
        self.groupID = groupID
        self.alias = alias
    }
}

/// Decides whether the DNS proxy may answer a name itself instead of resolving it. Clone-only feature; the vendor product blocks the
/// connection after resolution. Built from an effective policy (profile already resolved, see `Configuration.policy(forProfile:)`
/// and the service's `ConfigurationProjection`), so a group switched off for the active profile is a disabled group here.
///
/// It owns no matching or ranking of its own (ISP-CORE-01, BUG-CORE-02): whether a rule is a switched-on filter rule, which names it
/// matches and whether its lifetime is in effect come from `RuleMatcher`; which rule ranks above which, the blocklist gateway and the
/// credit walk come from `CandidateRanking`, as for the engine. What is its own is the projection onto the facts a query carries.
///
/// Conservative by design: a name is blocked only when the verdict cannot depend on anything the DNS query does not carry.
/// - A deny rule counts when it is enabled, its group is enabled, its destination is a domain or host, it is in effect (lifetime),
///   and it has no process pattern, user, ports, transport, protocol number, helper, profile, and direction nil or outgoing.
/// - A deny for one program or user never blocks a name: macOS answers all programs from one cache and merges their identical questions,
///   so the blocked answer for that program would reach the others for up to a minute. The filter refuses its connection instead.
/// - Name matching is the engine's: a domain rule matches itself and everything below it on a label boundary, a host rule only the
///   exact name; names are lowercase ACE; entries a blocklist group disabled (`disabledDomains`, `disabledHosts`) are ignored,
///   and so is a blocklist for the names it has an exception for (`RuleGroup.exceptions`).
/// - Whitelist behaviour: if any enabled allow rule with a domain or host destination matches the name (whatever process, port or
///   transport it names), the name is not blocked here and the filter decides per connection.
/// - Ranking: a deny counts only when the ranking (`CandidateRanking.outranksForCertain`, and the blocklist gateway
///   `CandidateRanking.blocklistHitReplaces` for a blocklist entry) puts it above every allow or ask rule with an any destination, and
///   every ask rule for the name, that may apply to the query. Such a rule may apply unless the query shows it cannot (another
///   process or user, a lifetime that has ended); its ports, transport, helper and profile are unknown here, so they do not rule it out.
///   Allow and ask rules with an address destination (IP, CIDR, local network, multicast, broadcast, Bonjour) are not consulted:
///   they match by the address the answer would give, which the query does not carry (a documented exception to engine parity).
/// - Credit: when several deny rules block a name, the one credited is the one the engine credits, through the same walk
///   (`CandidateRanking.credit`): ordinary winners, the strongest blocklist hits, the gateway between them, then list order.
/// Lookup is by dictionary over the name's label suffixes, so a list of hundreds of thousands of entries costs a few hash probes.
/// The ranking is computed once per rule when the matcher is built, so a query only checks whether the outranking rules apply.
public struct DNSBlockMatcher: Sendable {
    private struct Entry: Sendable {
        let id: String
        let groupID: String?
        let position: Int
        let lifetime: Lifetime?
        /// Indices into `overrides` of the rules this entry does not outrank for certain.
        let outrankedBy: [Int]
        let isBlocklist: Bool
        let isHost: Bool
    }
    /// A deny that applies to the query, with the length of the name or suffix it matched.
    private struct Survivor {
        let entry: Entry
        let length: Int
    }
    /// What the gateway says for an ordinary deny: whether a blocklist hit of each kind replaces it.
    private struct GatewayReplacement: Sendable {
        let host: Bool
        let domain: Bool
    }
    /// An allow or ask rule that can outrank a deny: any destination, or (ask only) a host or domain listed in `askHosts`/`askDomains`.
    private struct Override: Sendable {
        let id: String
        let anyDestination: Bool
        let process: IdentityPattern?
        let userID: UInt32?
        let lifetime: Lifetime?
    }
    /// An allow rule for a name: it keeps the name resolving while its lifetime has not certainly ended.
    private struct Allow: Sendable {
        let id: String
        let lifetime: Lifetime?
    }
    /// The policy, which holds the blocklist entries: they are looked up in its index and not copied into tables of this type.
    private let rules: RuleMatcher
    /// The overrides that may outrank a blocklist entry, which ranks by its kind alone.
    private var blocklistOutrankedBy: (host: [Int], domain: [Int]) = ([], [])
    private var hasBlocklistNames = false
    private var overrides: [Override] = []
    private var askHosts: [String: [Int]] = [:]
    private var askDomains: [String: [Int]] = [:]
    private var denyHosts: [String: [Entry]] = [:]
    private var denyDomains: [String: [Entry]] = [:]
    private var allowHosts: [String: [Allow]] = [:]
    private var allowDomains: [String: [Allow]] = [:]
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

    /// Validates the policy as the engine does (`PolicyValidator`). Throws what `PolicyEngine.init` throws.
    public init(policy: Policy, options: PolicyEngine.Options = PolicyEngine.Options()) throws {
        self.init(compiled: try PolicyValidator.validate(policy, options: options))
    }

    /// Reuses an engine the caller has already built (the service builds one per policy change).
    public init(engine: PolicyEngine) { self.init(compiled: engine.compiled) }

    /// Built from a policy already validated, the one the caller's `PolicyEngine` was built from.
    public init(compiled: CompiledPolicy) {
        trailingDot = compiled.options.trailingDot
        let matcher = RuleMatcher(compiled: compiled)
        rules = matcher
        guard compiled.policy.filterEnabled != false else { return }
        let ranking = CandidateRanking(compiled: compiled)
        let overrideRules = indexOverrides(compiled.policy.rules, matcher)
        let ordinaryDenies = indexNames(compiled.policy.rules, matcher, ranking, overrideRules: overrideRules)
        rankOrdinaryDenies(ordinaryDenies, matcher, ranking)
    }

    /// A rule the DNS matcher looks at: a switched-on filter rule.
    private static func live(_ rule: Rule, _ matcher: RuleMatcher) -> Bool { matcher.isFilterRule(rule) && matcher.isSwitchedOn(rule) }
    /// Whether a deny holds for whoever asks, so that its answer may reach every program (see the type comment).
    private static func holdsForEveryone(_ rule: Rule) -> Bool { rule.process == nil && rule.userID == nil }

    /// Allow and ask rules that the engine may rank above a deny for this name (see the type comment). Returns them in index order.
    private mutating func indexOverrides(_ rules: RuleList, _ matcher: RuleMatcher) -> [Rule] {
        var overrideRules: [Rule] = []
        // Every packed rule is a deny.
        for rule in rules.individual where rule.action != .deny && Self.live(rule, matcher) && rule.direction != .incoming {
            let kind = rule.destination?.kind ?? .any
            let names = kind == .host || kind == .domain ? matcher.destinationNames(rule) : []
            guard kind == .any || (rule.action == .ask && !names.isEmpty) else { continue }
            let index = overrides.count
            overrides.append(Override(id: rule.id, anyDestination: kind == .any, process: rule.process, userID: rule.userID, lifetime: rule.lifetime))
            overrideRules.append(rule)
            for name in names {
                if kind == .host { askHosts[name, default: []].append(index) } else { askDomains[name, default: []].append(index) }
            }
        }
        return overrideRules
    }

    /// The overrides a deny does not outrank for certain. Blocklist entries rank by kind only (the gateway), so their list is
    /// computed once per kind and not per entry. An error in the ranking keeps the override (conservative: the name is then resolved).
    private struct OverrideRanking {
        let overrideRules: [Rule]
        let ranking: CandidateRanking
        func outrankedBy(_ rule: Rule) -> [Int] {
            overrideRules.indices.filter { (try? ranking.outranksForCertain(rule, overrideRules[$0])) != true }
        }
        func blocklistOutrankedBy(_ kind: DestinationKind) -> [Int] {
            overrideRules.indices.filter { (try? ranking.blocklistHitReplaces(overrideRules[$0], hitKind: kind)) != true }
        }
    }

    /// Indexes the allow and deny rules by name and returns the ordinary denies by position.
    private mutating func indexNames(_ rules: RuleList, _ matcher: RuleMatcher, _ ranking: CandidateRanking, overrideRules: [Rule]) -> [Int: Rule] {
        let overrideRanking = OverrideRanking(overrideRules: overrideRules, ranking: ranking)
        blocklistOutrankedBy = (overrideRanking.blocklistOutrankedBy(.host), overrideRanking.blocklistOutrankedBy(.domain))
        var ordinaryDenies: [Int: Rule] = [:]
        func add(_ position: Int, _ rule: Rule) {
            guard Self.live(rule, matcher), let kind = rule.destination?.kind, kind == .host || kind == .domain else { return }
            let names = matcher.destinationNames(rule)
            guard !names.isEmpty else { return }
            switch rule.action {
            case .ask: return
            case .allow:
                // Any allow that names the destination keeps the name resolvable, whatever else it restricts.
                let allow = Allow(id: rule.id, lifetime: rule.lifetime)
                for name in names {
                    if kind == .host { allowHosts[name, default: []].append(allow) } else { allowDomains[name, default: []].append(allow) }
                }
            case .deny:
                if matcher.isBlocklistEntry(rule) {
                    hasBlocklistNames = true
                    blockingNameCount += names.count
                } else if indexDeny(rule, position: position, names: names, ranking, overrideRanking) {
                    ordinaryDenies[position] = rule
                }
            }
        }
        rules.forEachIndividual(add)
        for (start, entries) in rules.packedRuns {
            if let group = matcher.compiled.groups[entries.groupID], group.isBlocklist {
                guard RuleActivity.isGroupOn(group) else { continue }
                let blocking = entries.blockingNames(besides: matcher.compiled.disabledEntries[group.id])
                hasBlocklistNames = hasBlocklistNames || blocking > 0
                blockingNameCount += blocking
            } else {
                // The same denies in an ordinary group rank as ordinary rules, one by one.
                for index in 0..<entries.count { add(start + index, entries.rule(at: index)) }
            }
        }
        return ordinaryDenies
    }

    /// Indexes an ordinary deny if a query can decide it (see the type comment). Returns whether it can.
    private mutating func indexDeny(
        _ rule: Rule, position: Int, names: [String], _ ranking: CandidateRanking, _ overrideRanking: OverrideRanking
    ) -> Bool {
        guard Self.holdsForEveryone(rule), rule.ports == nil, rule.transport == nil, rule.protocolNumber == nil, rule.helper == nil, rule.profileID == nil,
            rule.direction == nil || rule.direction == .outgoing
        else { return false }
        guard let host = try? ranking.blocklistHitReplaces(rule, hitKind: .host), let domain = try? ranking.blocklistHitReplaces(rule, hitKind: .domain)
        else { return false }
        gatewayReplacement[position] = GatewayReplacement(host: host, domain: domain)
        let isHost = rule.destination?.kind == .host
        let entry = Entry(
            id: rule.id, groupID: rule.groupID, position: position, lifetime: rule.lifetime, outrankedBy: overrideRanking.outrankedBy(rule),
            isBlocklist: false, isHost: isHost)
        for name in names {
            if isHost { denyHosts[name, default: []].append(entry) } else { denyDomains[name, default: []].append(entry) }
        }
        blockingNameCount += names.count
        return true
    }

    /// The switched-on blocklist entries that name `name` (a host entry) or a suffix of it (a domain entry), with the longest suffix each names.
    /// Entries of a list with an exception for `name` are left out.
    private func blocklistEntries(for name: String, suffixes: [String], at now: Date) -> [(entry: Entry, length: Int)] {
        guard hasBlocklistNames else { return [] }
        let excepting = rules.compiled.exceptions.groups(excepting: name, at: now)
        return rules.compiled.index.namedCandidates(for: name).compactMap { position in
            let rule = rules.compiled.policy.rules[position]
            guard rules.isBlocklistEntry(rule), Self.live(rule, rules), Self.holdsForEveryone(rule) else { return nil }
            guard !rules.isExcepted(rule, groups: excepting) else { return nil }
            let isHost = rule.destination?.kind == .host
            let names = rules.destinationNames(rule)
            guard let match = isHost ? names.first(where: { $0 == name }) : suffixes.first(where: names.contains) else { return nil }
            let entry = Entry(
                id: rule.id, groupID: rule.groupID, position: position, lifetime: rule.lifetime,
                outrankedBy: isHost ? blocklistOutrankedBy.host : blocklistOutrankedBy.domain, isBlocklist: true, isHost: isHost)
            return (entry, match.count)
        }
    }

    /// Ranks the ordinary denies that can apply to the same query: their names are equal or one is a label suffix of the other.
    private mutating func rankOrdinaryDenies(_ ordinaryDenies: [Int: Rule], _ matcher: RuleMatcher, _ ranking: CandidateRanking) {
        func related(_ name: String) -> [Entry] {
            Self.suffixes(of: name).flatMap { (denyHosts[$0] ?? []) + (denyDomains[$0] ?? []) }
        }
        for (position, rule) in ordinaryDenies {
            for name in matcher.destinationNames(rule) {
                for other in related(name) where other.position != position {
                    guard let otherRule = ordinaryDenies[other.position] else { continue }
                    do {
                        if try ranking.outranksForCertain(rule, otherRule) { outranks[position, default: []].insert(other.position) }
                        if try ranking.outranksForCertain(otherRule, rule) { outranks[other.position, default: []].insert(position) }
                    } catch {
                        unrankable.insert(position)
                        unrankable.insert(other.position)
                    }
                }
            }
        }
    }

    /// The rule that blocks `name` for `process`, or nil when the name must be resolved normally.
    /// - Parameter name: the queried name without trailing dot (a trailing dot is significant, as in the engine).
    /// - Parameter process: the process behind the query, resolved by the trusted adapter; nil when unknown, so an allow for any program may be its own.
    /// - Parameter userID: the effective user of the query; nil when unknown, so an allow for any user may be theirs.
    /// - Parameter now, bootID, loginSessionID: the facts lifetimes are checked against, as for a flow. `now` is the caller's clock (the
    ///   service's); there is no default, so a lifetime is never judged on a wall clock nobody chose.
    public func decision(
        name: String, process: ProcessIdentity?, userID: UInt32? = nil, now: Date, bootID: String? = nil, loginSessionID: String? = nil
    ) -> DNSBlockDecision? {
        decision(name: name, process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID, leavingOut: nil)
    }
    /// The same without the rules `omission` covers, to tell what else would block the name.
    public func decision(
        name: String, process: ProcessIdentity?, userID: UInt32?, now: Date, bootID: String?, loginSessionID: String?, leavingOut omission: RuleOmission?
    ) -> DNSBlockDecision? {
        guard !isEmpty else { return nil }
        let query = Query(process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID)
        let normalized = RuleMatcher.normalize(name, trailingDot: trailingDot)
        let suffixes = Self.suffixes(of: normalized)
        if isAllowed(normalized, suffixes: suffixes, query) { return nil }
        var candidates = ordinaryDenies(for: normalized, suffixes: suffixes) + blocklistEntries(for: normalized, suffixes: suffixes, at: now)
        if let omission { candidates.removeAll { omission.covers(ruleID: $0.entry.id, groupID: $0.entry.groupID) } }
        return strongest(candidates, naming: normalized, suffixes: suffixes, query)
    }

    /// The deny rules outside blocklists that name `name` or a domain above it, with the length each matched.
    private func ordinaryDenies(for name: String, suffixes: [String]) -> [(entry: Entry, length: Int)] {
        (denyHosts[name] ?? []).map { ($0, name.count) } + suffixes.flatMap { suffix in (denyDomains[suffix] ?? []).map { ($0, suffix.count) } }
    }

    /// The decision about `name` before it is looked up, or, with the `aliases` its answer holds, about those.
    public func decision(
        name: String, aliases: [String]?, process: ProcessIdentity?, userID: UInt32?, now: Date, bootID: String?, loginSessionID: String?,
        leavingOut omission: RuleOmission? = nil
    ) -> DNSBlockDecision? {
        guard let aliases else {
            return decision(
                name: name, process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID, leavingOut: omission)
        }
        return aliasDecision(
            aliases: aliases, of: name, process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID, leavingOut: omission)
    }

    /// The rule or blocklist entry that blocks `name` because of a name its answer points to (CNAME), or nil when the answer may be passed on.
    /// Each alias is judged as if it had been asked for itself, by deny rules and blocklists alike, and the first blocked one decides.
    ///
    /// What the person allowed for the name they asked for holds for its aliases too: an allow rule for `name` ends the check, and a list
    /// with an exception for `name` is not consulted. Otherwise allowing a site would have no effect while its alias is on a list.
    func aliasDecision(
        aliases: [String], of name: String, process: ProcessIdentity?, userID: UInt32? = nil, now: Date, bootID: String? = nil, loginSessionID: String? = nil,
        leavingOut omission: RuleOmission? = nil
    ) -> DNSBlockDecision? {
        guard !isEmpty, !aliases.isEmpty else { return nil }
        let query = Query(process: process, userID: userID, now: now, bootID: bootID, loginSessionID: loginSessionID)
        let asked = RuleMatcher.normalize(name, trailingDot: trailingDot)
        if isAllowed(asked, suffixes: Self.suffixes(of: asked), query) { return nil }
        let excepted = rules.compiled.exceptions.groups(excepting: asked, at: now)
        for alias in aliases {
            let normalized = RuleMatcher.normalize(alias, trailingDot: trailingDot)
            let suffixes = Self.suffixes(of: normalized)
            if isAllowed(normalized, suffixes: suffixes, query) { continue }
            let listed = blocklistEntries(for: normalized, suffixes: suffixes, at: now).filter { hit in !(hit.entry.groupID.map(excepted.contains) ?? false) }
            let candidates = (ordinaryDenies(for: normalized, suffixes: suffixes) + listed).filter { hit in
                omission?.covers(ruleID: hit.entry.id, groupID: hit.entry.groupID) != true
            }
            if let decision = strongest(candidates, naming: normalized, suffixes: suffixes, query) {
                return DNSBlockDecision(ruleID: decision.ruleID, groupID: decision.groupID, alias: normalized)
            }
        }
        return nil
    }

    /// What a query says about who asks and when, with the facts lifetimes are checked against.
    private struct Query {
        let process: ProcessIdentity?
        let userID: UInt32?
        let denyFacts: LifetimeFacts
        let allowFacts: LifetimeFacts

        init(process: ProcessIdentity?, userID: UInt32?, now: Date, bootID: String?, loginSessionID: String?) {
            self.process = process
            self.userID = userID
            // A deny needs every fact its lifetime names, and a query cannot consume a once-rule. An allow or an outranking rule counts
            // unless it has certainly ended (conservative).
            denyFacts = LifetimeFacts(now: now, processInstanceID: process?.instanceID, loginSessionID: loginSessionID, bootID: bootID, once: .ended)
            var facts = denyFacts
            facts.once = .live
            facts.missingTokenIsLive = true
            allowFacts = facts
        }
    }

    /// Whether an allow rule in effect names `name` or a domain above it.
    private func isAllowed(_ name: String, suffixes: [String], _ query: Query) -> Bool {
        func inEffect(_ allows: [Allow]?) -> Bool {
            allows?.contains { RuleMatcher.lifetimeInEffect($0.lifetime, of: $0.id, query.allowFacts) } == true
        }
        return inEffect(allowHosts[name]) || suffixes.contains { inEffect(allowDomains[$0]) }
    }

    /// The deny that is credited among the candidates that apply to the query and are not outranked by an allow or ask rule.
    private func strongest(_ candidates: [(entry: Entry, length: Int)], naming name: String, suffixes: [String], _ query: Query) -> DNSBlockDecision? {
        guard !candidates.isEmpty else { return nil }
        // Ask rules for this name; together with the any-destination rules they may outrank a deny.
        var askForName = askHosts[name] ?? []
        if !askDomains.isEmpty { for suffix in suffixes { askForName += askDomains[suffix] ?? [] } }
        func outranked(_ entry: Entry) -> Bool {
            entry.outrankedBy.contains { index in
                let override = overrides[index]
                return (override.anyDestination || askForName.contains(index))
                    && Self.overrideMayApply(override, query.process, query.userID, query.allowFacts)
            }
        }
        var survivors: [Int: Survivor] = [:]
        for (entry, length) in candidates where RuleMatcher.lifetimeInEffect(entry.lifetime, of: entry.id, query.denyFacts) && !outranked(entry) {
            if let known = survivors[entry.position], known.length >= length { continue }
            survivors[entry.position] = Survivor(entry: entry, length: length)
        }
        guard !survivors.isEmpty else { return nil }
        return credit(Array(survivors.values)).map { DNSBlockDecision(ruleID: $0.id, groupID: $0.groupID) }
    }

    /// The deny the engine credits among the survivors, through the engine's own walk and the rankings computed when the matcher was built.
    private func credit(_ survivors: [Survivor]) -> Entry? {
        let credit = CandidateRanking.credit(
            ordinary: survivors.filter { !$0.entry.isBlocklist && !unrankable.contains($0.entry.position) }, blocklist: survivors.filter(\.entry.isBlocklist),
            position: \.entry.position, strength: { CandidateRanking.HitStrength($0.entry.isHost ? .host : .domain, suffixLength: $0.length) },
            outranks: { outranks[$0.entry.position]?.contains($1.entry.position) == true },
            replaces: { winner, hit in gatewayReplacement[winner.entry.position].map { hit.entry.isHost ? $0.host : $0.domain } ?? false })
        return credit.outcomes.first?.entry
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

    /// An allow or ask rule that may outrank a deny counts unless the query shows it cannot apply: another process or user, or a
    /// lifetime that has certainly ended. Trust is ignored as for an allow in the engine (conservative).
    private static func overrideMayApply(_ override: Override, _ process: ProcessIdentity?, _ userID: UInt32?, _ facts: LifetimeFacts) -> Bool {
        if let wanted = override.userID, let userID, wanted != userID { return false }
        if let pattern = override.process, let process, !RuleMatcher.patternMatches(pattern, process, permitUnknownTrust: true, ignoreTrust: true) {
            return false
        }
        return RuleMatcher.lifetimeInEffect(override.lifetime, of: override.id, facts)
    }
}
