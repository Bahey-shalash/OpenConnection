import Foundation

public enum PolicyError: Error, CustomStringConvertible {
    case invalid(String)
    public var description: String {
        switch self {
        case .invalid(let message): message
        }
    }
}

/// Events that remove rules, modelling the vendor daemon's cleanup (spec row 19). The vendor matcher never reads
/// lifetimes: the daemon deletes expired and temporary rules, and the clone evaluates lifetimes only as a
/// compatibility check for callers that do not deliver these events.
public enum LifetimeEvent: Sendable {
    /// The earliest-expiry timer fired: untilDate rules whose deadline is earlier than `now` are removed.
    /// A rule whose deadline equals `now` is still live (High confidence).
    case timeAdvanced(to: Date)
    /// Start-up sweep: untilProcessExit, untilLogin, untilLogout and untilRestart rules go at once, untilDate rules
    /// are checked against `now` (High for the sweep result, Medium for which event triggers it).
    case daemonSweep(now: Date)
    /// A client connected: untilLogin rules are collected (Medium: inferred from the connection-setup routine).
    case clientConnected
    case processExited(instanceID: String)
    case loggedOut(sessionID: String)
    case restarted
}

/// Original matcher using recovered comparator fields and the verified ordinary/blocklist gateway.
/// Rule matching and lifecycle remain independently implemented; unresolved orderings stay explicit.
/// Behaviour is labelled with the rows of `private research notes` in `clone/README.md`.
public struct PolicyEngine {
    /// Choices for behaviour the evidence leaves open. Defaults are the documented best guesses.
    public struct Options: Sendable {
        /// Row 12, Medium: a DPI/SNI name (`Flow.assertedHostname`) is considered only if it is one of the
        /// DNS-verified names, and only to deny. Any other result discards it.
        public var adoptAssertedNameOnlyToDeny = true
        /// Row 21, Medium (default off): when the adapter reports a stored code requirement for the app or helper that
        /// is not satisfied, Allow, Ask and no-match results go to the alert in every mode (including Silent Allow).
        /// Deny still applies. The vendor's exact outcome table is runtime-only and unverified (differential test T4).
        public var alertOnUnsatisfiedStoredRequirement = false
        /// Rows 11 and 24: trailing dots are significant for the vendor. `stripOne` is a clone choice.
        public var trailingDot: HostnameNormalizer.TrailingDot = .significant
        /// Rows 15 and 25: the vendor's local-network test does not use adapter or interface information. Set true to also
        /// treat `Flow.isLocalNetwork == true` as local (the clone's pre-spec behaviour).
        public var adapterLocalNetworkFlagCounts = false
        public init() {}
    }

    private(set) var policy: Policy
    let options: Options
    private var consumedOnceRules: Set<String> = []
    private var onceDecisions: [String: Decision] = [:]
    /// Parsed address sets of list-valued IP destinations, keyed by rule ID. Built once at load time.
    private var addressSets: [String: IPAddressSet]
    /// Lowercase ACE host and domain values per rule ID.
    private var aceValues: [String: [String]]
    private let additionalLocalNetwork: IPAddressSet?
    private let additionalBroadcast: IPAddressSet?
    private struct DisabledEntries {
        var domains: Set<String>
        var hosts: Set<String>
        var ranges: Set<String>
    }
    private let disabledEntries: [String: DisabledEntries]
    /// Address rules of a blocklist group that has some of their values switched off (row 9, BUG-CORE-09): the remaining values as a set,
    /// or nil when every value is off. A value is off when its addresses lie inside one disabled range, however either is written.
    private let enabledAddressValues: [String: IPAddressSet?]

    public init(policy: Policy, options: Options = Options()) throws {
        guard Set(policy.rules.map(\.id)).count == policy.rules.count else { throw PolicyError.invalid("Duplicate rule ID") }
        let groups = policy.groups ?? []
        guard Set(groups.map(\.id)).count == groups.count else { throw PolicyError.invalid("Duplicate group ID") }
        var addressSets: [String: IPAddressSet] = [:]
        var aceValues: [String: [String]] = [:]
        for rule in policy.rules {
            guard !rule.id.isEmpty else { throw PolicyError.invalid("Empty rule ID") }
            if let group = rule.groupID, !groups.contains(where: { $0.id == group }) { throw PolicyError.invalid("Unknown group for \(rule.id)") }
            if let ports = rule.ports, ports.isEmpty || ports.contains(where: { $0.lower > $0.upper }) {
                throw PolicyError.invalid("Invalid port range for \(rule.id)")
            }
            if let destination = rule.destination {
                switch destination.kind {
                case .ip:
                    if let values = destination.values {
                        guard destination.value == nil, let set = try? IPAddressSet(values) else {
                            throw PolicyError.invalid("Invalid IP address list for \(rule.id)")
                        }
                        addressSets[rule.id] = set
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
                    guard (destination.value == nil || destination.values == nil), !names.isEmpty, ace.count == names.count else {
                        throw PolicyError.invalid("Invalid hostname for \(rule.id)")
                    }
                    aceValues[rule.id] = ace
                default: break
                }
            }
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
                if [.untilProcessExit, .untilLogout, .untilRestart, .untilLogin].contains(lifetime.kind) && lifetime.token == nil {
                    throw PolicyError.invalid("Missing lifetime token for \(rule.id)")
                }
            }
        }
        for rule in policy.rules {
            guard Int32(exactly: rule.priority ?? 0) != nil else { throw PolicyError.invalid("Priority outside recovered Int32 domain for \(rule.id)") }
            try Self.validateProtocol(rule)
            if rule.groupID.flatMap({ id in groups.first(where: { $0.id == id })?.isBlocklist }) == true {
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
        }
        var disabled: [String: DisabledEntries] = [:]
        for group in groups where group.disabledDomains != nil || group.disabledHosts != nil || group.disabledIPRanges != nil {
            guard group.isBlocklist else { throw PolicyError.invalid("Disabled blocklist entries on non-blocklist group \(group.id)") }
            disabled[group.id] = DisabledEntries(
                domains: Set((group.disabledDomains ?? []).map { HostnameNormalizer.aceName($0, trailingDot: options.trailingDot) ?? $0.lowercased() }),
                hosts: Set((group.disabledHosts ?? []).map { HostnameNormalizer.aceName($0, trailingDot: options.trailingDot) ?? $0.lowercased() }),
                ranges: Set((group.disabledIPRanges ?? []).map { $0.trimmingCharacters(in: .whitespaces) }))
        }
        var enabledAddressValues: [String: IPAddressSet?] = [:]
        for rule in policy.rules {
            guard let id = rule.groupID, let off = disabled[id], !off.ranges.isEmpty, let destination = rule.destination,
                destination.kind == .ip || destination.kind == .cidr
            else { continue }
            let offSet = try? IPAddressSet(off.ranges.filter { (try? IPAddressSet([$0])) != nil }.sorted())
            let values = destination.allValues
            let enabled = values.filter { value in
                if off.ranges.contains(value.trimmingCharacters(in: .whitespaces)) { return false }
                guard let offSet, let set = try? IPAddressSet([value]) else { return true }
                return !offSet.covers(set)
            }
            if enabled.count != values.count { enabledAddressValues[rule.id] = enabled.isEmpty ? .some(nil) : .some(try? IPAddressSet(enabled)) }
        }
        func addressSet(_ specifications: [String]?, _ what: String) throws -> IPAddressSet? {
            guard let specifications, !specifications.isEmpty else { return nil }
            guard let set = try? IPAddressSet(specifications) else { throw PolicyError.invalid("Invalid \(what) address list") }
            return set
        }
        self.additionalLocalNetwork = try addressSet(policy.localNetworkAddresses, "local-network")
        self.additionalBroadcast = try addressSet(policy.broadcastAddresses, "broadcast")
        self.policy = policy
        self.options = options
        self.addressSets = addressSets
        self.aceValues = aceValues
        self.disabledEntries = disabled
        self.enabledAddressValues = enabledAddressValues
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
    private static func namedProtocolNumber(_ transport: Transport?) -> UInt32? {
        switch transport {
        case .tcp: 6
        case .udp: 17
        case .icmp: 1
        default: nil
        }
    }

    // MARK: Rule removal (spec row 19)

    /// The earliest deadline among untilDate rules: when the vendor's expiry timer would fire next.
    public var nextExpiry: Date? { policy.rules.compactMap { $0.lifetime?.kind == .untilDate ? $0.lifetime?.deadline : nil }.min() }

    /// Removes the rules the event would delete and returns their IDs (sorted).
    @discardableResult
    public mutating func apply(_ event: LifetimeEvent) -> [String] {
        func expired(_ rule: Rule, _ now: Date) -> Bool { rule.lifetime?.kind == .untilDate && (rule.lifetime?.deadline.map { $0 < now } ?? false) }
        let doomed: (Rule) -> Bool
        switch event {
        case .timeAdvanced(let now): doomed = { expired($0, now) }
        case .daemonSweep(let now):
            doomed = { rule in
                guard let kind = rule.lifetime?.kind else { return false }
                return [.untilProcessExit, .untilLogin, .untilLogout, .untilRestart].contains(kind) || expired(rule, now)
            }
        case .clientConnected: doomed = { $0.lifetime?.kind == .untilLogin }
        case .processExited(let id): doomed = { $0.lifetime?.kind == .untilProcessExit && $0.lifetime?.token == id }
        case .loggedOut(let id): doomed = { $0.lifetime?.kind == .untilLogout && $0.lifetime?.token == id }
        case .restarted: doomed = { $0.lifetime?.kind == .untilRestart }
        }
        let removed = policy.rules.filter(doomed).map(\.id).sorted()
        policy.rules.removeAll(where: doomed)
        return removed
    }

    // MARK: Evaluation

    private enum TrustStatus { case notRequired, trusted, failed, unknown }

    private struct FilterEvaluation {
        var name: String?
        var kind: EvaluationKind
        var outcomes: [Rule]
        var limitations: [String]
        var alternates: [Rule]
        var candidateIDs: [String]
    }

    public mutating func evaluate(_ flow: Flow) -> Decision {
        if let previous = onceDecisions[flow.id] { return previous }
        // Row 14: with the filter off everything is allowed and no rule is looked at.
        if policy.filterEnabled == false {
            return Decision(
                flowID: flow.id, action: .allow, ruleID: nil, matchingRuleIDs: [], reason: "Network filter is disabled; every flow is allowed",
                hideFromMonitor: false, notify: false, playSound: false, selectionStatus: .filterDisabled)
        }
        let groups = Dictionary(uniqueKeysWithValues: (policy.groups ?? []).map { ($0.id, $0) })
        let names = evaluationNames(flow)
        func normalize(_ name: String) -> String { self.normalize(name) }
        let filterRules = policy.rules.filter { $0.presentation == nil && $0.bpfTarget != true }  // rows 2 and 22
        var matchedIDs = Set<String>()
        do {
            var evaluations = try names.map { try evaluateFilter(flow, name: $0, rules: filterRules, groups: groups) }
            // Row 12 (Medium): an asserted name that the DNS cache also knows is adopted only if it yields a deny.
            if flow.connectName == nil, flow.direction == .outgoing, options.adoptAssertedNameOnlyToDeny,
                let asserted = flow.assertedHostname.map(normalize),
                names.contains(where: { $0 == asserted })
            {
                let probe = try evaluateFilter(flow, name: asserted, rules: filterRules, groups: groups)
                if probe.kind == .deny { evaluations = [probe] }
            }
            for evaluation in evaluations { matchedIDs.formUnion(evaluation.candidateIDs) }
            let primary = evaluations[0]
            let kinds = Set(evaluations.map(\.kind))
            let mode = policy.mode ?? .interactive
            var limitations = Array(Set(evaluations.flatMap(\.limitations))).sorted()
            var warnings: [DecisionWarning] = []

            // Row 12: identical results agree; anything else is a contradiction. An unresolved clone-only result wins.
            let contradictory = !kinds.contains(.unresolved) && kinds.count > 1
            if contradictory { warnings.append(.contradictoryHostnameResults) }
            let combined: EvaluationKind = kinds.contains(.unresolved) ? .unresolved : (contradictory ? .noMatch : primary.kind)
            let modeAction: Action =
                switch mode {
                case .interactive: .ask
                case .silentAllow: .allow
                case .silentDeny: .deny
                }

            var action: Action
            var status: SelectionStatus
            var reason: String
            var ruleID: String? = nil
            var unresolvedIDs: [String]? = nil
            var consumable: Rule? = nil
            if contradictory {
                // Rows 12 and 14: no common result among the names; mode handling applies.
                action = modeAction
                status = .operationMode
                reason = "No common result for the evaluated names; operation mode applies"
            } else {
                switch combined {
                case .unresolved:
                    action = .ask
                    status = .unresolved
                    reason = "Selection requires unresolved identity, hostname or tie facts"
                    unresolvedIDs = primary.outcomes.map(\.id).sorted().nonEmpty
                case .allow, .deny, .ask:
                    // Candidates that share a verdict: the runtime comparison (T1c) showed the vendor crediting the first rule
                    // in list order, so it gets the attribution; the tie stays visible in the status and limitations.
                    let unique = primary.outcomes.first
                    let tied = primary.outcomes.count > 1
                    let rulesAction = primary.outcomes[0].action
                    if combined == .ask {
                        // An Ask winner follows the operation mode like a missing rule (row 14).
                        action = modeAction
                        status = mode == .interactive ? (unique != nil ? .mappedComparator : .ambiguousAttribution) : .operationMode
                        reason = mode == .interactive ? "Recovered mapped comparator and ordinary/blocklist gateway" : "Ask rule; operation mode applies"
                        if mode == .interactive { ruleID = unique?.id }
                        if tied, mode == .interactive { status = .ambiguousAttribution }
                    } else {
                        action = rulesAction
                        status = tied ? .ambiguousAttribution : .mappedComparator
                        reason = "Recovered mapped comparator and ordinary/blocklist gateway"
                        ruleID = unique?.id
                    }
                    if primary.outcomes.count > 1 {
                        unresolvedIDs = primary.outcomes.map(\.id).sorted()
                        limitations.append(
                            "Matching candidates share a verdict; the first in rule-list order is credited, as the vendor did in the runtime comparison (T1c)")
                    }
                    if mode == .interactive || combined != .ask { consumable = unique }
                case .noMatch:
                    action = modeAction
                    status = .operationMode
                    reason = "No matching rule; operation mode applies"
                }
            }
            // Row 21 (verified at runtime by T4, 27 October 2026): an unsatisfied stored code requirement keeps an Allow rule
            // from applying silently. Alert and Silent Allow show the identity alert; Silent Deny denies without one. Deny passes
            // through unchanged. The option stays off in the bare engine; the service turns it on when it guards identities.
            let requirementUnsatisfied = flow.process.storedRequirement == .unsatisfied || flow.helper?.storedRequirement == .unsatisfied
            if options.alertOnUnsatisfiedStoredRequirement, requirementUnsatisfied, combined != .deny, combined != .unresolved {
                action = mode == .silentDeny ? .deny : .ask
                warnings.append(.identityRequirementUnsatisfied)
                limitations.append(
                    mode == .silentDeny
                        ? "A stored code requirement is unsatisfied; Silent Deny denies without an alert (spec row 21, T4)"
                        : "A stored code requirement is unsatisfied; the flow goes to the identity alert (spec row 21, T4)")
            } else if mode == .silentAllow, action == .allow, status == .operationMode, !options.alertOnUnsatisfiedStoredRequirement {
                limitations.append(
                    "Vendor Silent Allow also consults stored code requirements; enable Options.alertOnUnsatisfiedStoredRequirement to model it "
                        + "(spec row 21, Medium)"
                )
            }
            let alternates = (combined == .ask || combined == .noMatch) ? primary.alternates : []
            let presentation = presentationMatches(flow, names: names, groups: groups, action: action)
            matchedIDs.formUnion(presentation.matched)

            var hit: BlocklistHit? = nil
            if combined == .deny || combined == .allow, primary.outcomes.count >= 1, let first = primary.outcomes.first,
                first.groupID.flatMap({ groups[$0]?.isBlocklist }) == true
            {
                let kind: BlocklistHit.Kind =
                    switch blocklistTag(first) {
                    case 2: .ip
                    case 0: .host
                    default: .domain
                    }
                hit = BlocklistHit(kind: kind, groupID: first.groupID, entry: first.destination?.allValues.first)
            }
            let named =
                evaluations.count > 1
                ? evaluations.map { NameResult(name: $0.name, kind: $0.kind, ruleID: $0.outcomes.count == 1 ? $0.outcomes[0].id : nil) } : nil
            let result = Decision(
                flowID: flow.id, action: action, ruleID: ruleID, matchingRuleIDs: matchedIDs.sorted(), reason: reason,
                hideFromMonitor: !presentation.hide.isEmpty, notify: !presentation.notify.isEmpty, playSound: !presentation.sound.isEmpty,
                selectionStatus: status, unresolvedRuleIDs: unresolvedIDs, limitations: limitations.isEmpty ? nil : limitations,
                alternateRuleIDs: alternates.isEmpty ? nil : alternates.map(\.id),
                warnings: warnings.isEmpty ? nil : warnings, nameResults: named,
                hidingRuleIDs: presentation.hide.nonEmpty, notifyingRuleIDs: presentation.notify.nonEmpty, soundRuleIDs: presentation.sound.nonEmpty,
                blocklistHit: hit, noRuleMatched: (!contradictory && combined == .noMatch) ? true : nil)
            if let consumable, consumable.lifetime?.kind == .once {
                consumedOnceRules.insert(consumable.id)
                onceDecisions[flow.id] = result
            }
            return result
        } catch {
            let ids = matchedIDs.sorted()
            return Decision(
                flowID: flow.id, action: .ask, ruleID: nil, matchingRuleIDs: ids, reason: "Recovered selection could not be evaluated", hideFromMonitor: false,
                notify: false, playSound: false, selectionStatus: .unresolved, unresolvedRuleIDs: ids, limitations: [String(describing: error)])
        }
    }

    /// Row 12: the names to evaluate. A known connect name is the only one; inbound flows get one evaluation
    /// without a name; otherwise every distinct DNS-verified name is evaluated separately, in order.
    private func evaluationNames(_ flow: Flow) -> [String?] {
        if let connect = flow.connectName, !connect.isEmpty { return [normalize(connect)] }
        if flow.direction == .incoming { return [nil] }
        var seen = Set<String>()
        var result: [String?] = []
        for name in flow.verifiedHostnames ?? [] where seen.insert(normalize(name)).inserted { result.append(normalize(name)) }
        return result.isEmpty ? [nil] : result
    }

    func normalize(_ name: String) -> String {
        HostnameNormalizer.aceName(name, trailingDot: options.trailingDot) ?? name.lowercased()
    }

    private func isEnabled(_ rule: Rule, _ flow: Flow, _ groups: [String: RuleGroup]) -> Bool {
        rule.enabled != false && (rule.groupID.flatMap { groups[$0]?.enabled } ?? true) && (rule.profileID == nil || rule.profileID == flow.profileID)
            && (rule.userID == nil || rule.userID == flow.userID) && (rule.direction == nil || rule.direction == flow.direction)
            && (rule.transport == nil || rule.transport == flow.transport) && protocolMatches(rule, flow) && portsMatch(rule.ports, flow.remotePort)
            && lifetimeMatches(rule, flow)
    }

    private func identityMatchesAll(_ rule: Rule, _ flow: Flow) -> Bool {
        // Allow rules handle a required trusted signature separately (row 6); other actions keep the clone's conjunction.
        let ignoreTrust = rule.action == .allow && rule.presentation == nil
        return identityMatches(rule.process, flow.process, permitUnknownTrust: true, ignoreTrust: ignoreTrust)
            && (rule.helper == nil || flow.helper.map { identityMatches(rule.helper, $0, permitUnknownTrust: true, ignoreTrust: ignoreTrust) } == true)
    }

    private func trustStatus(_ rule: Rule, _ flow: Flow) -> TrustStatus {
        var required = false
        var unknown = false
        for (pattern, identity) in [(rule.process, flow.process as ProcessIdentity?), (rule.helper, flow.helper)] where pattern?.requireTrustedSignature == true
        {
            required = true
            switch identity?.signatureTrusted {
            case false?: return .failed
            case nil: unknown = true
            case true?: break
            }
        }
        return !required ? .notRequired : (unknown ? .unknown : .trusted)
    }

    private func evaluateFilter(_ flow: Flow, name: String?, rules: [Rule], groups: [String: RuleGroup]) throws -> FilterEvaluation {
        let candidates = rules.filter { rule in
            isEnabled(rule, flow, groups) && identityMatchesAll(rule, flow) && destinationMatches(rule, flow, name: name)
        }
        var ordinary: [Rule] = []
        var blocklist: [Rule] = []
        var failedTrust: [Rule] = []
        for rule in candidates {
            if groups[rule.groupID ?? ""]?.isBlocklist == true {
                blocklist.append(rule)
            } else if rule.action == .allow && trustStatus(rule, flow) == .failed {
                failedTrust.append(rule)
            }  // row 6: non-matching, kept as alternate
            else {
                ordinary.append(rule)
            }
        }
        let candidateIDs = (ordinary + blocklist).map(\.id)
        let winners = try ordinary.filter { candidate in
            try !ordinary.contains { other in
                guard other.id != candidate.id else { return false }
                return try outranksForCertain(other, candidate)
            }
        }
        var outcomes: [Rule] = []
        let hits = strongestBlocklistHits(blocklist, name: name)
        if winners.isEmpty {
            outcomes = hits
        } else {
            for winner in winners {
                let hit = try hits.filter { try blocklistHitReplaces(winner, entry: $0) }
                outcomes.append(contentsOf: hit.isEmpty ? [winner] : hit)
            }
        }
        // In rule-list order, so a tie of identical verdicts can credit the first rule as the vendor does (T1c).
        let position = Dictionary(rules.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        outcomes = Array(Dictionary(outcomes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values)
            .sorted { (position[$0.id] ?? .max, $0.id) < (position[$1.id] ?? .max, $1.id) }

        // Alternates (row 6, Medium): failed-trust allows that would have outranked every winner, best two.
        var alternates: [Rule] = []
        if !failedTrust.isEmpty {
            let live = failedTrust.filter { failed in !winners.contains { (try? possibleOrderings($0, failed)) == [.above] } }
            func dominators(_ rule: Rule) -> Int { live.filter { $0.id != rule.id && (try? possibleOrderings($0, rule)) == [.above] }.count }
            alternates = Array(live.sorted { (dominators($0), $0.id) < (dominators($1), $1.id) }.prefix(2))
        }
        if outcomes.isEmpty {
            return FilterEvaluation(name: name, kind: .noMatch, outcomes: [], limitations: [], alternates: alternates, candidateIDs: candidateIDs)
        }
        let unknownTrust = outcomes.filter { rule in
            (rule.process?.requireTrustedSignature == true && flow.process.signatureTrusted == nil)
                || (rule.helper?.requireTrustedSignature == true && flow.helper?.signatureTrusted == nil)
        }
        let actions = Set(outcomes.map { $0.action.rawValue })
        let tiedOnce = outcomes.count > 1 && outcomes.contains { $0.lifetime?.kind == .once }
        let unresolved = !unknownTrust.isEmpty || actions.count > 1 || tiedOnce
        var limitations: [String] = []
        if !unknownTrust.isEmpty { limitations.append("Trusted-signature information is missing; an allow requirement cannot be treated as satisfied") }
        if actions.count > 1 {
            limitations.append("Comparator-equal or unclassified executable-pattern candidates disagree; vendor Set tie order is not established")
        }
        if tiedOnce { limitations.append("A tied once-rule cannot be consumed without a unique selected rule") }
        if winners.contains(where: {
            ($0.process != nil && ExecutableIdentifyingProperty.rank($0.process) == nil)
                || ($0.helper != nil && ExecutableIdentifyingProperty.rank($0.helper) == nil)
        }) {
            limitations.append("Executable identifying-property classes are unavailable in this schema; possible recovered pattern ranks were retained")
        }
        let kind: EvaluationKind = unresolved ? .unresolved : (outcomes[0].action == .allow ? .allow : (outcomes[0].action == .deny ? .deny : .ask))
        return FilterEvaluation(name: name, kind: kind, outcomes: outcomes, limitations: limitations, alternates: alternates, candidateIDs: candidateIDs)
    }

    /// Rows 1 and 20: hide, notify and sound matchers. Every matching rule counts; there is no winner.
    /// Legacy flags on filter rules behave like separate rules with the same criteria and no condition.
    private func presentationMatches(_ flow: Flow, names: [String?], groups: [String: RuleGroup], action: Action) -> (
        hide: [String], notify: [String], sound: [String], matched: Set<String>
    ) {
        var hide = Set<String>()
        var notify = Set<String>()
        var sound = Set<String>()
        for rule in policy.rules {
            var entries: [(PresentationKind, NotificationCondition)] = []
            if let kind = rule.presentation {
                entries.append((kind, rule.notificationCondition ?? .always))
            } else {
                if rule.hideFromMonitor == true { entries.append((.hideFromMonitor, .always)) }
                if rule.notify == true { entries.append((.notify, .always)) }
                if rule.playSound == true { entries.append((.playSound, .always)) }
            }
            guard !entries.isEmpty, rule.bpfTarget != true, isEnabled(rule, flow, groups),
                identityMatches(rule.process, flow.process, permitUnknownTrust: true, ignoreTrust: false),
                rule.helper == nil || flow.helper.map({ identityMatches(rule.helper, $0, permitUnknownTrust: true, ignoreTrust: false) }) == true,
                names.contains(where: { destinationMatches(rule, flow, name: $0) })
            else { continue }
            for (kind, condition) in entries {
                switch kind {
                case .hideFromMonitor: hide.insert(rule.id)
                case .notify, .playSound:
                    let fires: Bool
                    switch condition {
                    case .always: fires = true
                    case .allowedOnly: fires = action == .allow
                    case .deniedOnly: fires = action == .deny
                    }
                    if fires { if kind == .notify { notify.insert(rule.id) } else { sound.insert(rule.id) } }
                }
            }
        }
        return (hide.sorted(), notify.sorted(), sound.sorted(), hide.union(notify).union(sound))
    }

    /// Row 7 plus row 9: IP hits beat host hits beat domain hits; among domain hits the longest suffix wins.
    private func strongestBlocklistHits(_ rules: [Rule], name: String?) -> [Rule] {
        guard !rules.isEmpty else { return [] }
        // Actual search hits IP before exact hostname before domain. Numeric tags do not
        // represent this order, so compare the explicit category order separately.
        let rank: (Rule) -> Int = { rule in
            switch self.blocklistTag(rule) {
            case 2: 3
            case 0: 2
            default: 1
            }
        }
        let best = rules.map(rank).max()
        let top = rules.filter { rank($0) == best }
        guard best == 1, let name else { return top }
        let longest = top.map { domainMatchLength($0, name) }.max() ?? 0
        return top.filter { domainMatchLength($0, name) == longest }
    }
    private func domainMatchLength(_ rule: Rule, _ name: String) -> Int {
        effectiveNames(rule, groups: nil).filter { name == $0 || name.hasSuffix("." + $0) }.map(\.count).max() ?? 0
    }
    private func blocklistTag(_ rule: Rule) -> UInt8 {
        switch rule.destination?.kind {
        case .ip, .cidr: 2
        case .host: 0
        default: 1
        }
    }
    /// Host or domain values of a rule that are not disabled in their blocklist group (row 9). Shared with `DNSBlockMatcher`.
    func effectiveDestinationNames(_ rule: Rule) -> [String] { effectiveNames(rule, groups: nil) }
    /// Host or domain values of a rule that are not disabled in their blocklist group (row 9).
    private func effectiveNames(_ rule: Rule, groups: [String: RuleGroup]?) -> [String] {
        let values = aceValues[rule.id] ?? []
        guard let id = rule.groupID, let disabled = disabledEntries[id] else { return values }
        let skip = rule.destination?.kind == .host ? disabled.hosts : disabled.domains
        return values.filter { !skip.contains($0) }
    }

    /// Whether `lhs` ranks above `rhs` for every possible executable-pattern class: the test that drops an ordinary candidate.
    /// Shared with `DNSBlockMatcher`, so the DNS proxy ranks rules as the filter does.
    func outranksForCertain(_ lhs: Rule, _ rhs: Rule) throws -> Bool { try possibleOrderings(lhs, rhs) == [.above] }
    /// Whether a blocklist hit of `entry`'s kind replaces the ordinary winner (the recovered gateway, rows 7 and 9).
    /// Shared with `DNSBlockMatcher`.
    func blocklistHitReplaces(_ winner: Rule, entry: Rule) throws -> Bool {
        // Sentinel rank differs from every supported ordinary endpoint, so unknown
        // executable-pattern classification cannot affect this gateway comparison.
        let projected = try projection(winner, primary: 1, via: 1)
        return try PrecedenceBlocklistGateway.shouldSearch(candidate: projected)
            && PrecedenceBlocklistGateway.shouldPreserveSearchResult(candidate: projected, resultTag: blocklistTag(entry))
    }

    private func possibleOrderings(_ lhs: Rule, _ rhs: Rule) throws -> Set<PrecedenceRuleOrdering> {
        // A pattern carrying a valid identifying-property string has a determined class; others stay unknown.
        func ranks(_ pattern: IdentityPattern?) -> [UInt8] { ExecutableIdentifyingProperty.rank(pattern).map { [$0] } ?? [1, 2, 3] }
        let leftPrimary = ranks(lhs.process)
        let rightPrimary = ranks(rhs.process)
        let leftVia = ranks(lhs.helper)
        let rightVia = ranks(rhs.helper)
        var orders: Set<PrecedenceRuleOrdering> = []
        for lp in leftPrimary {
            for rp in rightPrimary {
                if lhs.process == rhs.process && lp != rp { continue }
                for lv in leftVia {
                    for rv in rightVia {
                        if lhs.helper == rhs.helper && lv != rv { continue }
                        orders.insert(try PrecedenceRuleComparator.compare(projection(lhs, primary: lp, via: lv), projection(rhs, primary: rp, via: rv)))
                    }
                }
            }
        }
        return orders
    }

    private func projection(_ rule: Rule, primary: UInt8, via: UInt8) throws -> PrecedenceRuleCandidate {
        let destination = rule.destination ?? Destination(.any)
        let endpoint: PrecedenceEndpointFields
        switch destination.kind {
        case .any: endpoint = PrecedenceEndpointFields(rawKind: 0)
        case .ip: endpoint = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: addressSets[rule.id]?.cardinality ?? 1)
        case .cidr:
            guard let value = destination.value, let part = value.split(separator: "/").first,
                let declared = value.split(separator: "/").last.flatMap({ Int($0) }), let (address, prefix) = IPAddress.network(String(part), prefix: declared)
            else { throw PolicyError.invalid("Missing validated CIDR") }
            endpoint = PrecedenceEndpointFields(rawKind: 1, ipAddressCount: pow(2, Double(address.bytes.count * 8 - prefix)))
        case .host: endpoint = PrecedenceEndpointFields(rawKind: 2, dnsNamesCount: UInt64(destination.allValues.count))
        case .domain:
            endpoint = PrecedenceEndpointFields(
                rawKind: 3, dnsNamesCount: UInt64(destination.allValues.count),
                domainLabelSum: destination.allValues.reduce(0) { $0 + UInt64(normalize($1).split(separator: ".").count) })
        case .localNetwork: endpoint = PrecedenceEndpointFields(rawKind: 4)
        case .multicast: endpoint = PrecedenceEndpointFields(rawKind: 7)
        case .broadcast: endpoint = PrecedenceEndpointFields(rawKind: 10)
        case .bonjour: endpoint = PrecedenceEndpointFields(rawKind: 11)
        }
        let protocolNumber: UInt32
        if let raw = rule.protocolNumber {
            protocolNumber = raw
        } else {
            protocolNumber =
                switch rule.transport {
                case nil: 0
                case .tcp: 6
                case .udp: 17
                case .icmp: 1
                case .other: throw PolicyError.invalid("Unmapped IP protocol")
                }
        }
        let fields = PrecedenceRuleFields(
            priority: Int32(rule.priority ?? 0), portCount: portCardinality(rule.ports), protocolNumber: protocolNumber,
            primaryPatternRank: rule.process == nil ? 0 : primary, viaPatternRank: rule.helper == nil ? 0 : via, userID: rule.userID.map(UInt64.init),
            direction: rule.direction.map { $0 == .incoming ? 0 : 1 } ?? 2, action: rule.action == .allow ? 1 : (rule.action == .deny ? 2 : 3))
        return PrecedenceRuleCandidate(rule: fields, endpoint: endpoint)
    }

    private func portCardinality(_ ranges: [PortRange]?) -> UInt64 {
        guard let ranges else { return 65_536 }
        let sorted = ranges.sorted { $0.lower < $1.lower }
        var count: UInt64 = 0
        var start: UInt32 = 0
        var end: UInt32 = 0
        var hasRange = false
        for range in sorted {
            let lower = UInt32(range.lower)
            let upper = UInt32(range.upper)
            if !hasRange {
                start = lower
                end = upper
                hasRange = true
            } else if lower <= end + 1 {
                end = max(end, upper)
            } else {
                count += UInt64(end - start + 1)
                start = lower
                end = upper
            }
        }
        return count + (hasRange ? UInt64(end - start + 1) : 0)
    }

    private func identityMatches(_ pattern: IdentityPattern?, _ actual: ProcessIdentity, permitUnknownTrust: Bool = false, ignoreTrust: Bool = false) -> Bool {
        Self.patternMatches(pattern, actual, permitUnknownTrust: permitUnknownTrust, ignoreTrust: ignoreTrust)
    }
    /// The engine's process-pattern test, shared with `DNSBlockMatcher`.
    static func patternMatches(_ pattern: IdentityPattern?, _ actual: ProcessIdentity, permitUnknownTrust: Bool = false, ignoreTrust: Bool = false) -> Bool {
        guard let pattern else { return true }
        return (pattern.path == nil || pattern.path == actual.path) && (pattern.codeIdentifier == nil || pattern.codeIdentifier == actual.codeIdentifier)
            && (pattern.teamIdentifier == nil || pattern.teamIdentifier == actual.teamIdentifier) && ExecutableIdentifyingProperty.matches(pattern, actual)
            && (ignoreTrust || pattern.requireTrustedSignature != true || actual.signatureTrusted == true
                || (permitUnknownTrust && actual.signatureTrusted == nil))
    }
    /// Raw-number rules compare IP protocol numbers; named transports derive theirs when the flow has none.
    private func protocolMatches(_ rule: Rule, _ flow: Flow) -> Bool {
        guard let wanted = rule.protocolNumber else { return true }
        let derived: UInt32? =
            switch flow.transport {
            case .tcp: 6
            case .udp: 17
            case .icmp: 1
            case .other: nil
            }
        return (flow.protocolNumber ?? derived) == wanted
    }
    private func portsMatch(_ ranges: [PortRange]?, _ port: UInt16?) -> Bool {
        guard let ranges else { return true }
        guard let port else { return false }
        return ranges.contains { ($0.lower...$0.upper).contains(port) }
    }
    /// Row 19: lifetimes are a compatibility check. The vendor removes rules instead (see `apply(_:)`).
    /// A rule is live until its deadline is earlier than now, so it is still live when they are equal.
    private func lifetimeMatches(_ rule: Rule, _ flow: Flow) -> Bool {
        guard let lifetime = rule.lifetime else { return true }
        switch lifetime.kind {
        case .forever: return true
        case .once: return !consumedOnceRules.contains(rule.id)
        case .untilDate: return lifetime.deadline.map { flow.timestamp <= $0 } ?? false
        case .untilProcessExit: return lifetime.token == flow.process.instanceID
        case .untilLogout, .untilLogin: return lifetime.token == flow.loginSessionID
        case .untilRestart: return lifetime.token == flow.bootID
        }
    }
    private func destinationMatches(_ rule: Rule, _ flow: Flow, name: String?) -> Bool {
        guard let destination = rule.destination else { return true }
        switch destination.kind {
        case .any: return true
        case .host:
            guard let name else { return false }
            return effectiveNames(rule, groups: nil).contains(name)
        case .domain:
            guard let name else { return false }
            return effectiveNames(rule, groups: nil).contains { name == $0 || name.hasSuffix("." + $0) }
        case .ip, .cidr:
            if let enabled = enabledAddressValues[rule.id] {
                guard let enabled else { return false }
                return enabled.contains(flow.remoteAddress)
            }
            if destination.kind == .cidr { return destination.value.map { IPAddress(flow.remoteAddress)?.belongs(to: $0) == true } ?? false }
            if let set = addressSets[rule.id] { return set.contains(flow.remoteAddress) }
            return destination.value.flatMap(IPAddress.init) == IPAddress(flow.remoteAddress)
        case .localNetwork:
            // Rows 15 and 25: built-in set plus the user's additional ranges. Interface subnets are not used.
            if options.adapterLocalNetworkFlagCounts && flow.isLocalNetwork == true { return true }
            guard let address = IPAddress(flow.remoteAddress) else { return false }
            return address.isBuiltInLocalNetwork || additionalLocalNetwork?.contains(flow.remoteAddress) == true
        case .multicast: return IPAddress(flow.remoteAddress)?.isMulticast == true
        case .broadcast: return IPAddress(flow.remoteAddress)?.isBuiltInBroadcast == true || additionalBroadcast?.contains(flow.remoteAddress) == true
        case .bonjour: return IPAddress(flow.remoteAddress)?.isBonjourAddress == true  // row 15: address set, not ".local" names
        }
    }
    /// Lowercase ACE form (rows 10 and 11). A name that cannot be encoded keeps its lowercase text, so it never equals a valid rule value.
    static func normalizedHostname(_ name: String) -> String {
        HostnameNormalizer.aceName(name) ?? name.lowercased()
    }
    static func validHostname(_ name: String) -> Bool { HostnameNormalizer.aceName(name) != nil }
}

private extension Array {
    var nonEmpty: [Element]? { isEmpty ? nil : self }
}
