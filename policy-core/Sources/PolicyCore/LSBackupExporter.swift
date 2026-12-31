import Foundation

/// Maps the clone's `Configuration` to an `LSBackupDocument`. A rule is carried only if the backup can state it
/// without changing what it matches; otherwise it is omitted and reported. Fields with no `.lsbackup` key are dropped
/// with a report entry (unless clone extensions are requested). Original code.
struct LSBackupExporter {
    let configuration: Configuration
    let options: LSBackupExportOptions
    private var findings = LSBackupFindings()

    init(configuration: Configuration, options: LSBackupExportOptions) {
        self.configuration = configuration
        self.options = options
    }

    mutating func run() throws -> (LSBackupDocument, LSBackupReport) {
        try configuration.validate()
        let policy = configuration.policy
        let groups = policy.groups ?? []
        var document = LSBackupDocument()
        document.bundleVersion = LSBackup.writerBundleVersion
        document.factoryRuleSetVersion = options.factoryRuleSetVersion
        let ext = options.includeCloneExtensions

        for group in groups {
            if group.name == nil {
                findings.add(
                    .note, path: "group \(group.id)", key: "name", scope: "groups.name",
                    "the group has no name; none is written (the dictionary key is the group ID)")
            }
            document.groups[group.id] = LSBackupGroup(
                userProvidedName: group.name, userProvidedDescription: group.descriptionText, isActive: group.enabled, isBlocklist: group.isBlocklist)
        }
        var domains = Set<String>()
        var hosts = Set<String>()
        var ranges = Set<String>()
        var differing = false
        var previous: (Set<String>, Set<String>, Set<String>)?
        for group in groups where group.isBlocklist {
            let current = (Set(group.disabledDomains ?? []), Set(group.disabledHosts ?? []), Set(group.disabledIPRanges ?? []))
            domains.formUnion(current.0)
            hosts.formUnion(current.1)
            ranges.formUnion(current.2)
            if let previous, previous != current { differing = true }
            previous = current
        }
        document.disabledDomainsInLists = domains.sorted()
        document.disabledHostNamesInLists = hosts.sorted()
        document.disabledIPAddressRangesInLists = ranges.sorted()
        if differing, !ext {
            findings.add(
                .lossy, path: "groups", key: "disabledDomainsInLists",
                "the backup keeps one disabled-entry list for all blocklists, but these blocklists disable different entries; the union was "
                    + "written, so a restore disables an entry in every blocklist that has it"
            )
        }

        for profile in configuration.profiles {
            var backup = LSBackupProfile(name: profile.name)
            if ext {
                backup.cloneMode = profile.mode
                backup.clonePriority = profile.priority
            } else {
                if profile.mode != .interactive {
                    findings.add(
                        .lossy, path: "profile \(profile.id)", key: "mode", scope: "profiles.mode",
                        "the profile's operation mode (\(profile.mode.rawValue)) has no .lsbackup key and was dropped")
                }
                if profile.priority != 0 {
                    findings.add(
                        .lossy, path: "profile \(profile.id)", key: "priority", scope: "profiles.priority",
                        "the profile's priority (\(profile.priority)) has no .lsbackup key and was dropped")
                }
            }
            document.profiles[profile.id] = backup
            document.networkTriggers += triggers(of: profile)
        }
        if !configuration.profiles.isEmpty {
            findings.add(
                .assumption, path: "networkTriggers", key: "networkTriggers",
                "the inner fields of a network trigger are not in the spec; written as the profile ID plus the four network conditions (a guess)")
        }
        if ext {
            document.noProfilePseudoProfile.cloneMode = policy.mode ?? .interactive
        } else if (policy.mode ?? .interactive) != .interactive {
            findings.add(.lossy, path: "policy", key: "mode", "the operation mode (\(policy.mode!.rawValue)) has no .lsbackup key and was dropped")
        }
        if let id = options.defaultProfileID {
            if configuration.profiles.contains(where: { $0.id == id }) {
                document.defaultProfile = id
            } else {
                findings.add(.note, path: "defaultProfile", key: "defaultProfile", "the default profile \(id) does not exist; left out")
            }
        }
        let carriesPolicy = policy.filterEnabled == false || policy.localNetworkAddresses?.isEmpty == false || policy.broadcastAddresses?.isEmpty == false
        var groupsDisabledInProfiles: [String: [String]] = [:]
        for group in groups {
            if let profiles = group.disabledInProfiles?.sorted(), !profiles.isEmpty { groupsDisabledInProfiles[group.id] = profiles }
        }
        let listExceptions = Dictionary(
            groups.compactMap { group in group.exceptions.flatMap { $0.isEmpty ? nil : (group.id, $0) } }, uniquingKeysWith: { first, _ in first })
        if ext {
            document.cloneExtension = LSBackupCloneExtension(
                mode: policy.mode ?? .interactive, filterEnabled: policy.filterEnabled, localNetworkAddresses: policy.localNetworkAddresses,
                broadcastAddresses: policy.broadcastAddresses, groupsDisabledInProfiles: groupsDisabledInProfiles.isEmpty ? nil : groupsDisabledInProfiles,
                listExceptions: listExceptions.isEmpty ? nil : listExceptions,
                disabledEntries: differing ? Dictionary(uniqueKeysWithValues: groups.filter(\.isBlocklist).map { ($0.id, .init($0)) }) : nil)
        } else {
            for id in groupsDisabledInProfiles.keys.sorted() {
                findings.add(
                    .lossy, path: "group \(id)", key: "disabledInProfiles",
                    "the group is switched off in profile(s) \(groupsDisabledInProfiles[id]!.joined(separator: ", ")); the backup has no key for that "
                        + "(only the OpenConnection extension carries it), so a restore applies the group in every profile")
            }
            for id in listExceptions.keys.sorted() {
                findings.add(
                    .lossy, path: "group \(id)", key: "exceptions",
                    "the list has \(listExceptions[id]!.count) exception(s); the backup has no key for them (only the OpenConnection extension carries "
                        + "them), so a restore blocks those names again")
            }
        }
        if !ext, carriesPolicy {
            if policy.filterEnabled == false {
                findings.add(.lossy, path: "policy", key: "filterEnabled", "the filter-off switch has no .lsbackup key and was dropped")
            }
            if policy.localNetworkAddresses?.isEmpty == false {
                findings.add(.lossy, path: "policy", key: "localNetworkAddresses", "the extra local-network addresses have no .lsbackup key and were dropped")
            }
            if policy.broadcastAddresses?.isEmpty == false {
                findings.add(.lossy, path: "policy", key: "broadcastAddresses", "the broadcast addresses have no .lsbackup key and were dropped")
            }
        }

        var omitted = 0
        var userIDs = Set(options.additionalUserIDs.map { Int($0) })
        for rule in policy.rules {
            if let backups = convert(rule) {
                document.rules.append(contentsOf: backups)
                if let uid = rule.userID { userIDs.insert(Int(uid)) }
            } else {
                omitted += 1
            }
        }
        document.users = userIDs.sorted().map { LSBackupUser(uid: $0) }
        document.globalDefaults = options.globalDefaults
        if !document.rules.isEmpty {
            findings.add(
                .metadata, path: "rules", key: "creationDate", "creation and modification dates are not kept by the clone; every rule was given the export date"
            )
            findings.add(
                .assumption, path: "rules", key: "owner",
                "owner scope 1 is written for rules that belong to every user (a guess: the spec gives only the write condition)")
        }
        let report = LSBackupReport(
            findings: findings.items, sourceRuleCount: policy.rules.count, carriedRuleCount: policy.rules.count - omitted, omittedRuleCount: omitted,
            versionMismatch: nil)
        return (document, report)
    }

    // MARK: Rules

    private struct Problem: Error { var reason: String }

    /// nil on success means "no process". The final check accepts any valid identifying property, because a backup
    /// stores the property string itself (`path.`, `appGroup.` and `identifier.` keys included).
    private static func processString(_ pattern: IdentityPattern?) -> Result<String?, Problem> {
        guard let pattern else { return .success(nil) }
        if pattern.requireTrustedSignature == true {
            return .failure(Problem(reason: "the trusted-signature requirement can only be stated for an allow rule that matches any process"))
        }
        let value: String
        if let property = pattern.identifyingProperty {
            let parts =
                property.hasPrefix("identifier.")
                ? property.dropFirst("identifier.".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init) : []
            let consistent: Bool
            if property.hasPrefix("/") {
                consistent = (pattern.path == nil || pattern.path == property) && pattern.codeIdentifier == nil && pattern.teamIdentifier == nil
            } else if property.hasPrefix("identifier.") {
                consistent =
                    pattern.path == nil && (pattern.teamIdentifier == nil || parts.first == pattern.teamIdentifier)
                    && (pattern.codeIdentifier == nil || (parts.count > 1 && parts[1] == pattern.codeIdentifier))
            } else {
                consistent = pattern.path == nil && pattern.codeIdentifier == nil && pattern.teamIdentifier == nil
            }
            guard consistent else { return .failure(Problem(reason: "path, Code ID fields and identifying property disagree")) }
            value = property
        } else if let path = pattern.path, pattern.teamIdentifier == nil, pattern.codeIdentifier == nil {
            value = path
        } else if let team = pattern.teamIdentifier, let code = pattern.codeIdentifier, pattern.path == nil {
            value = "identifier.\(team)/\(code)"
        } else {
            return .failure(Problem(reason: "this combination of path, team and code identifier is not a single path or Code ID"))
        }
        guard ExecutableIdentifyingProperty.valid(value) else {
            return .failure(Problem(reason: "\"\(value)\" is not a valid executable identifying property"))
        }
        return .success(value)
    }

    private mutating func triggers(of profile: Profile) -> [LSBackupNetworkTrigger] {
        if !options.includeCloneExtensions, profile.networks.contains(where: { $0.routerHardwareAddress != nil }) {
            findings.add(
                .lossy, path: "profile \(profile.id)", key: "routerHardwareAddress", scope: "profiles.routerHardwareAddress",
                "a router's hardware address has no .lsbackup key and was dropped")
        }
        return profile.networks.map { network in
            var trigger = LSBackupNetworkTrigger(
                profile: profile.id, interfaceName: network.interfaceName, networkFingerprint: network.networkFingerprint, wifiSSID: network.wifiSSID,
                vpnRemoteHostname: network.vpnRemoteHostname)
            if options.includeCloneExtensions { trigger.cloneRouterHardwareAddress = network.routerHardwareAddress }
            return trigger
        }
    }

    private mutating func convert(_ rule: Rule) -> [LSBackupRule]? {
        let path = "rule \(rule.id)"
        var blockers: [(key: String, reason: String)] = []
        var out = LSBackupRule()
        out.creationDate = options.exportDate
        out.modificationDate = options.exportDate
        out.origin = 0
        out.cloneID = options.includeCloneExtensions ? rule.id : nil

        // Owner
        if let uid = rule.userID { out.uid = Int(uid) } else { out.owner = 1 }

        // Action
        var action: LSBackupAction
        switch rule.presentation {
        case .hideFromMonitor?: action = .hideFromMonitor
        case .notify?: action = .notify
        case .playSound?: action = .playSound
        case nil: action = rule.action == .allow ? .allow : (rule.action == .deny ? .deny : .ask)
        }
        if action == .notify || action == .playSound {
            switch rule.notificationCondition ?? .always {
            case .always: break
            case .allowedOnly: out.notificationActionCondition = 1
            case .deniedOnly: out.notificationActionCondition = 2
            }
        }
        out.action = action

        // Processes
        let trustedOnly =
            rule.process.map {
                $0.requireTrustedSignature == true && $0.path == nil && $0.codeIdentifier == nil && $0.teamIdentifier == nil && $0.identifyingProperty == nil
            } ?? false
        if trustedOnly, action == .allow {
            out.requiresTrustedSignatureForAnyProcess = true
        } else {
            switch Self.processString(rule.process) {
            case .success(let value): out.process = value
            case .failure where options.includeCloneExtensions: (out.process, out.cloneProcess) = (LSBackupKeys.noProgram, rule.process)
            case .failure(let problem):
                blockers.append(("process", trustedOnly ? "the trusted-signature requirement can only be stated for an allow rule" : problem.reason))
            }
        }
        switch Self.processString(rule.helper) {
        case .success(let value): out.via = value
        case .failure where options.includeCloneExtensions: (out.via, out.cloneHelper) = (LSBackupKeys.noProgram, rule.helper)
        case .failure(let problem): blockers.append(("helper", problem.reason))
        }
        if rule.requiresLocalIdentityBaseline == true {
            if options.includeCloneExtensions {
                out.cloneRequiresLocalIdentityBaseline = true
            } else {
                blockers.append(("requiresLocalIdentityBaseline", "the stricter identity check has no .lsbackup key, so the rule would match more processes"))
            }
        }
        if rule.bpfTarget == true { blockers.append(("bpfTarget", "the BPF expression has no key in the spec")) }

        // Endpoint
        switch rule.destination?.kind ?? .any {
        case .any: out.remote = .any
        case .localNetwork: out.remote = .localNet
        case .multicast: out.remote = .multicast
        case .broadcast: out.remote = .broadcast
        case .bonjour: out.remote = .bonjour
        case .host, .domain:
            let values = rule.destination?.allValues ?? []
            let names = values.compactMap { HostnameNormalizer.aceName($0, trailingDot: .significant) }
            if values.isEmpty || names.count != values.count { blockers.append(("destination", "hostname is not representable")) }
            out.remote = rule.destination?.kind == .domain ? .domains(names) : .hosts(names)
        case .ip, .cidr:
            let specs = rule.destination?.allValues ?? []
            if let set = try? IPAddressSet(specs), let ranges = LSRulesSyntax.intervalStrings(set) ?? (options.includeCloneExtensions ? specs : nil) {
                out.remote = .addresses(ranges)
                if rule.destination?.kind == .cidr {
                    findings.add(.normalized, path: path, key: "destination", scope: "cidr", "a CIDR block was written as an inclusive address range")
                }
            } else {
                blockers.append(("destination", "address list is not representable"))
            }
        }

        // Direction, priority, ports, protocol
        switch rule.direction {
        case .incoming?: out.direction = .incoming
        case .outgoing?: out.direction = .outgoing
        case nil: out.direction = .both
        }
        let priority = rule.priority ?? 0
        if VendorValueLimits.priorityRange.contains(priority) {
            out.priority = priority
        } else {
            blockers.append(("priority", "priority \(priority) is outside the vendor range 0...4"))
        }
        out.disabled = rule.enabled == false
        if let ports = rule.ports {
            let ranges = LSRulesSyntax.merge(ports.map { LSRulesPortRange($0.lower, $0.upper) })
            if ranges.count == 1, ranges[0].lower == 0, ranges[0].upper == 65535 {
                findings.add(
                    .normalized, path: path, key: "ports", scope: "ports.full",
                    "an explicit 0-65535 equals the vendor's \"any port\" and is not written, so a flow without a port now matches this rule as well")
            } else {
                out.ports = ranges.map { $0.lower == $0.upper ? String($0.lower) : "\($0.lower)-\($0.upper)" }.joined(separator: ",")
            }
        }
        switch (rule.transport, rule.protocolNumber) {
        case (_, let number?):
            if VendorValueLimits.protocolNumberRange.contains(number) {
                out.protocolNumber = Int(number)
            } else {
                blockers.append(("protocolNumber", "protocol \(number) is outside 1...255"))
            }
        case (.tcp?, nil): out.protocolNumber = 6
        case (.udp?, nil): out.protocolNumber = 17
        case (.icmp?, nil): out.protocolNumber = 1
        default: break
        }

        // Lifetime
        if let lifetime = rule.lifetime, lifetime.kind != .forever {
            if let stored = lifetime.kind.vendorStoredValue {
                out.lifetime = stored
                if lifetime.kind == .untilDate {
                    out.expiryDate = lifetime.deadline
                } else {
                    findings.add(
                        .lossy, path: path, key: "lifetime", scope: "lifetime.token",
                        "a rule tied to a process, login session or boot is written without its token; the vendor's start-up sweep removes such "
                            + "rules, and this codec's import does too"
                    )
                }
            } else {
                blockers.append(("lifetime", "the clone-only \"once\" lifetime has no vendor value (the vendor's Once creates no rule)"))
            }
        }
        if rule.isApproved == false { out.approved = false }
        out.notes = rule.notes
        out.group = rule.groupID
        out.profile = rule.profileID

        if !blockers.isEmpty {
            for blocker in blockers { findings.add(.omittedRule, path: path, key: blocker.key, "rule left out: \(blocker.reason)", ruleSkipped: true) }
            return nil
        }
        var result = [out]
        // Legacy presentation flags are separate entries with the same criteria (spec row 1).
        if rule.presentation == nil {
            for (flag, extra) in [(rule.hideFromMonitor, LSBackupAction.hideFromMonitor), (rule.notify, .notify), (rule.playSound, .playSound)]
            where flag == true {
                // Without the signature the entry would hide or announce the connections of every program.
                guard !trustedOnly || options.includeCloneExtensions else {
                    findings.add(
                        .lossy, path: path, key: extra.word, scope: "trusted.\(extra.word)",
                        "the \(extra.word) flag was dropped: such an entry cannot say that it is only for programs with a trusted signature")
                    continue
                }
                var entry = out
                entry.action = extra
                entry.notificationActionCondition = nil
                entry.cloneID = nil
                if trustedOnly {
                    entry.requiresTrustedSignatureForAnyProcess = nil
                    (entry.process, entry.cloneProcess) = (LSBackupKeys.noProgram, rule.process)
                }
                result.append(entry)
                findings.add(
                    .note, path: path, key: extra.word, scope: "legacy.\(extra.word)",
                    "the \(extra.word) flag was written as a separate rule with the same criteria, as the vendor model has it")
            }
        }
        return result
    }
}
