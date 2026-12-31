import Foundation

/// What a rule's lifetime is checked against: the facts a flow carries, or the fewer facts a DNS query carries.
struct LifetimeFacts {
    /// A once-rule is live until a flow consumes it. A DNS query cannot consume one, so it states the answer it needs.
    enum Once {
        case liveUnless(consumed: Set<String>)
        case live
        case ended
    }
    var now: Date
    var processInstanceID: String?
    var loginSessionID: String?
    var bootID: String?
    var once: Once
    /// Whether a lifetime whose token cannot be checked (the fact is missing) counts as live.
    var missingTokenIsLive = false

    /// The fact a token-bound lifetime is compared with.
    func fact(for binding: LifetimeTokenBinding) -> String? {
        switch binding {
        case .processInstance: processInstanceID
        case .loginSession: loginSessionID
        case .boot: bootID
        }
    }

    /// A flow carries every fact; a token with no fact to compare against has ended.
    init(_ flow: Flow, consumedOnceRules: Set<String>) {
        self.init(
            now: flow.timestamp, processInstanceID: flow.process.instanceID, loginSessionID: flow.loginSessionID, bootID: flow.bootID,
            once: .liveUnless(consumed: consumedOnceRules))
    }
    init(now: Date, processInstanceID: String?, loginSessionID: String?, bootID: String?, once: Once, missingTokenIsLive: Bool = false) {
        self.now = now
        self.processInstanceID = processInstanceID
        self.loginSessionID = loginSessionID
        self.bootID = bootID
        self.once = once
        self.missingTokenIsLive = missingTokenIsLive
    }
}

/// Whether a rule applies (ISP-CORE-01): switched on, in scope for the flow, in effect, the identity and the destination. The one
/// owner of these tests for the engine, the presentation matchers and `DNSBlockMatcher`, so a change to any of them reaches all three.
struct RuleMatcher: Sendable {
    let compiled: CompiledPolicy

    // MARK: Facts of the rule alone

    /// Rows 2 and 22: presentation rules and BPF-target rules are not filter rules.
    func isFilterRule(_ rule: Rule) -> Bool { rule.presentation == nil && rule.bpfTarget != true }
    /// The rule and its group are switched on.
    func isSwitchedOn(_ rule: Rule) -> Bool { RuleActivity.isSwitchedOn(rule, group: rule.groupID.flatMap { compiled.groups[$0] }) }
    func isBlocklistEntry(_ rule: Rule) -> Bool { rule.groupID.flatMap { compiled.groups[$0]?.isBlocklist } == true }
    /// Host or domain values of a rule that are not disabled in their blocklist group (row 9), as lowercase ACE.
    func destinationNames(_ rule: Rule) -> [String] {
        let values = compiled.names(of: rule)
        guard let id = rule.groupID, let disabled = compiled.disabledEntries[id] else { return values }
        let skip = rule.destination?.kind == .host ? disabled.hosts : disabled.domains
        return values.filter { !skip.contains($0) }
    }

    /// Whether `rule` is a name entry of one of `groups`, the blocklists that leave the evaluated name out (`ListExceptionIndex.groups`).
    func isExcepted(_ rule: Rule, groups: Set<String>) -> Bool {
        guard !groups.isEmpty, let id = rule.groupID, groups.contains(id) else { return false }
        return rule.destination?.kind == .host || rule.destination?.kind == .domain
    }

    // MARK: Names

    /// Lowercase ACE form (rows 10 and 11). A name that cannot be encoded keeps its lowercase text, so it never equals a valid rule value.
    func normalize(_ name: String) -> String { Self.normalize(name, trailingDot: compiled.options.trailingDot) }
    static func normalize(_ name: String, trailingDot: HostnameNormalizer.TrailingDot) -> String {
        if let ace = HostnameNormalizer.aceName(name, trailingDot: trailingDot) { return ace }
        // A domain rule compares the end of the name, so the root dot has to go here too.
        return (trailingDot == .stripOne && name.hasSuffix(".") ? String(name.dropLast()) : name).lowercased()
    }
    /// Row 12: the names to evaluate. A known connect name is the only one; inbound flows get one evaluation
    /// without a name; otherwise every distinct DNS-verified name is evaluated separately, in order.
    func evaluationNames(_ flow: Flow) -> [String?] {
        if let connect = flow.connectName, !connect.isEmpty { return [normalize(connect)] }
        if flow.direction == .incoming { return [nil] }
        var seen = Set<String>()
        var result: [String?] = []
        for name in flow.verifiedHostnames ?? [] where seen.insert(normalize(name)).inserted { result.append(normalize(name)) }
        return result.isEmpty ? [nil] : result
    }

    // MARK: Facts of the flow

    /// Switched on and in scope for the flow: profile, user, direction, transport, protocol, ports and lifetime.
    func isEnabled(_ rule: Rule, for flow: Flow, lifetime facts: LifetimeFacts) -> Bool {
        isSwitchedOn(rule) && RuleActivity.isInProfile(rule, flow.profileID) && (rule.userID == nil || rule.userID == flow.userID)
            && (rule.direction == nil || rule.direction == flow.direction) && (rule.transport == nil || rule.transport == flow.transport)
            && protocolMatches(rule, flow) && portsMatch(rule.ports, flow.servicePort) && Self.lifetimeInEffect(rule.lifetime, of: rule.id, facts)
    }

    /// The process and helper patterns; an unknown trust state matches. `ignoringTrust` leaves a required trusted signature to the
    /// caller (the filter does so for allow rules, row 6). A block with a path follows a program that macOS runs from another folder; an
    /// allow only when the program is known to be the same one, else the person is asked again.
    func identityMatches(_ rule: Rule, _ flow: Flow, ignoringTrust ignoreTrust: Bool) -> Bool {
        func matches(_ pattern: IdentityPattern?, _ actual: ProcessIdentity) -> Bool {
            if rule.action == .allow, let path = pattern?.path, path != actual.path,
                !StablePathKey.isSameProgram(path, actual.path) || !Self.isProven(actual, by: pattern)
            {
                return false
            }
            return Self.patternMatches(pattern, actual, permitUnknownTrust: true, ignoreTrust: ignoreTrust)
        }
        return matches(rule.process, flow.process) && (rule.helper == nil || flow.helper.map { matches(rule.helper, $0) } == true)
    }

    /// Whether something nobody else can copy says that the program is the one the pattern was written for: the requirement stored for it, or the
    /// developer the pattern names. An identifier alone is no proof, because anyone can sign with it.
    private static func isProven(_ actual: ProcessIdentity, by pattern: IdentityPattern?) -> Bool {
        if actual.storedRequirement == .satisfied { return true }
        guard let pattern, let team = pattern.teamIdentifier, let identifier = pattern.codeIdentifier else { return false }
        return team == actual.teamIdentifier && identifier == actual.codeIdentifier && actual.signatureTrusted == true
    }

    /// The process-pattern test. A path that is also the identifying property, as in an imported rule, is compared as that property.
    static func patternMatches(_ pattern: IdentityPattern?, _ actual: ProcessIdentity, permitUnknownTrust: Bool = false, ignoreTrust: Bool = false) -> Bool {
        guard let pattern else { return true }
        return (pattern.path.map { $0 == pattern.identifyingProperty || StablePathKey.isSameProgram($0, actual.path) } ?? true)
            && (pattern.codeIdentifier == nil || pattern.codeIdentifier == actual.codeIdentifier)
            && (pattern.teamIdentifier == nil || pattern.teamIdentifier == actual.teamIdentifier) && ExecutableIdentifyingProperty.matches(pattern, actual)
            && (ignoreTrust || pattern.requireTrustedSignature != true || actual.signatureTrusted == true
                || (permitUnknownTrust && actual.signatureTrusted == nil))
    }

    /// Row 19: lifetimes are a compatibility check. The vendor removes rules instead (here the service does, `ConfigurationService.removeEndedRules`).
    /// A rule is live until its deadline is earlier than now, so it is still live when they are equal.
    static func lifetimeInEffect(_ lifetime: Lifetime?, of ruleID: String, _ facts: LifetimeFacts) -> Bool {
        guard let lifetime else { return true }
        switch lifetime.kind {
        case .forever: return true
        case .once:
            switch facts.once {
            case .liveUnless(let consumed): return !consumed.contains(ruleID)
            case .live: return true
            case .ended: return false
            }
        case .untilDate: return lifetime.deadline != nil && !lifetime.hasExpired(at: facts.now)
        case .untilProcessExit, .untilLogout, .untilRestart, .untilLogin:
            return lifetime.kind.tokenBinding.flatMap(facts.fact(for:)).map { $0 == lifetime.token } ?? facts.missingTokenIsLive
        }
    }

    /// Raw-number rules compare IP protocol numbers; named transports derive theirs when the flow has none.
    private func protocolMatches(_ rule: Rule, _ flow: Flow) -> Bool {
        guard let wanted = rule.protocolNumber else { return true }
        return (flow.protocolNumber ?? PolicyValidator.namedProtocolNumber(flow.transport)) == wanted
    }
    private func portsMatch(_ ranges: [PortRange]?, _ port: UInt16?) -> Bool {
        guard let ranges else { return true }
        guard let port else { return false }
        return ranges.contains { ($0.lower...$0.upper).contains(port) }
    }

    func destinationMatches(_ rule: Rule, _ flow: Flow, name: String?) -> Bool {
        guard let destination = rule.destination else { return true }
        switch destination.kind {
        case .any: return true
        case .host:
            guard let name else { return false }
            return destinationNames(rule).contains(name)
        case .domain:
            guard let name else { return false }
            return destinationNames(rule).contains { name == $0 || name.hasSuffix("." + $0) }
        case .ip, .cidr:
            if let enabled = compiled.enabledAddressValues[rule.id] {
                guard let enabled else { return false }
                return enabled.contains(flow.remoteAddress)
            }
            if destination.kind == .cidr { return destination.value.map { IPAddress(flow.remoteAddress)?.belongs(to: $0) == true } ?? false }
            if let set = compiled.addressSets[rule.id] { return set.contains(flow.remoteAddress) }
            return destination.value.flatMap(IPAddress.init) == IPAddress(flow.remoteAddress)
        case .localNetwork:
            // Rows 15 and 25: built-in set plus the user's additional ranges. Interface subnets are not used.
            if compiled.options.adapterLocalNetworkFlagCounts && flow.isLocalNetwork == true { return true }
            return compiled.localNetwork.contains(flow.remoteAddress)
        case .multicast: return IPAddress(flow.remoteAddress)?.isMulticast == true
        case .broadcast:
            return IPAddress(flow.remoteAddress)?.isBuiltInBroadcast == true || compiled.additionalBroadcast?.contains(flow.remoteAddress) == true
        case .bonjour: return IPAddress(flow.remoteAddress)?.isBonjourAddress == true  // row 15: address set, not ".local" names
        }
    }
}
