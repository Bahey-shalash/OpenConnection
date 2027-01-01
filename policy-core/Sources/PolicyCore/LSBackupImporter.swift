import Foundation
import CryptoKit

/// Maps an `LSBackupDocument` to OpenConnection's `Configuration`. Nothing is guessed silently: a rule that cannot be carried
/// faithfully is left out and reported, a field with no model counterpart is dropped and reported.
struct LSBackupImporter {
    let document: LSBackupDocument
    let options: LSBackupImportOptions
    var findings = LSBackupFindings()

    init(document: LSBackupDocument, options: LSBackupImportOptions) {
        self.document = document
        self.options = options
    }

    mutating func run(versionMismatch: LSBackupVersionMismatch?) throws -> LSBackupImportResult {
        var groups: [RuleGroup] = []
        var stateKeys = Set<String>()
        for id in document.groups.keys.sorted() {
            let source = document.groups[id]!
            let named = source.userProvidedName ?? source.factoryName
            groups.append(
                RuleGroup(
                    id: id, enabled: source.isActive ?? true, isBlocklist: source.isBlocklist ?? false, name: named,
                    descriptionText: source.userProvidedDescription ?? source.factoryDescription))
            stateKeys.formUnion(source.unmappedKeys)
            if source.userProvidedName == nil, source.factoryName != nil {
                findings.add(.note, path: "groups[\"\(id)\"]", key: "factoryName", scope: "groups.factoryName", "the factory name was used as the group name")
            }
        }
        for key in stateKeys.sorted() {
            findings.add(
                .lossy, path: "groups", key: key,
                "group state \"\(key)\" (online list, update or bookkeeping data) has no counterpart in an OpenConnection group and was dropped")
        }

        // Profiles and networks.
        var profiles: [Profile] = []
        var ignoredLists = false
        var ignoredDNS = false
        for id in document.profiles.keys.sorted() {
            let source = document.profiles[id]!
            let mode = source.cloneMode ?? interpretSilentMode(source.silentModeChange, path: "profiles[\"\(id)\"].silentModeChange") ?? .interactive
            profiles.append(
                Profile(
                    id: id, name: source.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? source.name! : id, mode: mode,
                    priority: source.clonePriority ?? 0))
            if source.name == nil || source.name!.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                findings.add(.normalized, path: "profiles[\"\(id)\"]", key: "name", scope: "profiles.name", "the profile has no name; its ID was used")
            }
            if !source.ruleGroupsToActivate.isEmpty || !source.ruleGroupsToDeactivate.isEmpty { ignoredLists = true }
            if let dns = source.dnsEncryptionExceptions, dns != .array([]), dns != .object([:]), dns != .null { ignoredDNS = true }
        }
        if ignoredLists {
            findings.add(
                .lossy, path: "profiles", key: "ruleGroupsToActivate",
                "profiles that switch rule groups on or off (ruleGroupsToActivate, ruleGroupsToDeactivate) cannot be kept: an OpenConnection profile only "
                    + "selects the rules that name it"
            )
        }
        if ignoredDNS {
            findings.add(
                .lossy, path: "profiles", key: "dnsEncryptionExceptions",
                "per-profile DNS encryption exceptions are not part of an OpenConnection profile and were dropped")
        }
        let profileIDs = Set(profiles.map(\.id))
        for (index, trigger) in document.networkTriggers.enumerated() {
            let path = "networkTriggers[\(index)]"
            guard let id = trigger.profile, profileIDs.contains(id) else {
                findings.add(.unsupported, path: path, key: "profile", scope: "networkTriggers.profile", "the trigger names no known profile; dropped")
                continue
            }
            let match = NetworkMatch(
                interfaceName: trigger.interfaceName, networkFingerprint: trigger.networkFingerprint,
                routerHardwareAddress: trigger.cloneRouterHardwareAddress, wifiSSID: trigger.wifiSSID, vpnRemoteHostname: trigger.vpnRemoteHostname)
            guard match.isWellFormed else {
                findings.add(
                    .unsupported, path: path, key: "networkTriggers", scope: "networkTriggers.empty",
                    "the trigger has none of the four conditions OpenConnection can match (interface, fingerprint, SSID, VPN host); dropped")
                continue
            }
            profiles[profiles.firstIndex { $0.id == id }!].networks.append(match)
        }
        if !document.networkTriggers.isEmpty {
            findings.add(
                .assumption, path: "networkTriggers", key: "networkTriggers",
                "the fields of a network trigger are not known for certain; "
                    + "read as profile plus interface, fingerprint, SSID and VPN host under several likely names")
        }

        // Policy-level state.
        var mode = document.cloneExtension?.mode ?? document.noProfilePseudoProfile.cloneMode
        if mode == nil { mode = interpretSilentMode(document.noProfilePseudoProfile.silentModeChange, path: "noProfilePseudoProfile.silentModeChange") }
        var defaultProfile: String?
        if let id = document.defaultProfile {
            if profileIDs.contains(id) {
                defaultProfile = id
            } else {
                findings.add(.lossy, path: "defaultProfile", key: "defaultProfile", "names profile \"\(id)\", which is not in the backup; dropped")
            }
        }

        // Rules.
        let groupIDs = Set(groups.map(\.id))
        var rules: [Rule] = []
        var seen: [String: (path: String, index: Int)] = [:]
        rules.reserveCapacity(document.rules.count)
        for (index, source) in document.rules.enumerated() {
            let path = "rules[\(index)]"
            guard var rule = map(source, path: path, groupIDs: groupIDs, profileIDs: profileIDs) else { continue }
            if let id = source.cloneID, !id.isEmpty, id.utf8.count <= PolicyValidator.maximumIDBytes, seen[id] == nil {
                rule.id = id
            } else {
                if let id = source.cloneID, !id.isEmpty {
                    findings.add(
                        .note, path: path, key: LSBackupKeys.cloneRuleID, scope: "dupid",
                        "\(seen[id] == nil ? "an overlong" : "a repeated") \(LSBackupKeys.cloneRuleID) was replaced by a content-derived ID")
                }
                rule.id = try Self.derivedID(rule)
            }
            if let first = seen[rule.id] {
                findings.add(.duplicate, path: path, scope: "duplicate", "identical to \(first.path); the repeat was dropped")
                // One of the two was in force in the source.
                if rule.enabled != false { rules[first.index].enabled = nil }
                continue
            }
            seen[rule.id] = (path, rules.count)
            rules.append(rule)
        }

        // A blocklist group whose members are not plain global denies cannot stay a blocklist in this model.
        for index in groups.indices where groups[index].isBlocklist {
            let members = rules.filter { $0.groupID == groups[index].id }
            if (try? PolicyValidator.validate(Policy(rules: members, groups: [groups[index]]))) == nil {
                groups[index].isBlocklist = false
                findings.add(
                    .lossy, path: "groups[\"\(groups[index].id)\"]", key: "isBlocklist", scope: "blocklist.downgrade",
                    "the list's entries are not plain global denies with a host, domain or address, so it was imported as an ordinary group")
            }
        }
        switchOffListEntries(in: &groups)
        applyExtension(to: &groups, profileIDs: profileIDs)

        var policy = Policy(rules: rules, groups: groups, mode: mode ?? .interactive)
        policy.filterEnabled = document.cloneExtension?.filterEnabled
        policy.localNetworkAddresses = document.cloneExtension?.localNetworkAddresses
        policy.broadcastAddresses = document.cloneExtension?.broadcastAddresses
        var configuration = Configuration(policy: policy, profiles: profiles)
        try validateOrDropBadRules(&configuration)

        self.noteIgnored()
        let users = LSBackup.users(in: document)
        let report = LSBackupReport(
            findings: findings.items, sourceRuleCount: document.rules.count, carriedRuleCount: configuration.policy.rules.count,
            omittedRuleCount: document.rules.count - configuration.policy.rules.count, versionMismatch: versionMismatch)
        return LSBackupImportResult(
            document: document, configuration: configuration, globalDefaults: document.globalDefaults, defaultProfileID: defaultProfile, users: users,
            report: report)
    }

    /// The backup holds one disabled-entry list per kind for all blocklists. Our own keys say it for each, where they differ.
    private mutating func switchOffListEntries(in groups: inout [RuleGroup]) {
        let blocklists = groups.indices.filter { groups[$0].isBlocklist }
        if let entries = document.cloneExtension?.disabledEntries {
            for index in blocklists {
                let off = entries[groups[index].id]
                groups[index].disabledDomains = off?.domains.map { canonicalNames($0) }
                groups[index].disabledHosts = off?.hosts.map { canonicalNames($0) }
                groups[index].disabledIPRanges = off?.ipRanges
            }
        } else if !blocklists.isEmpty {
            for index in blocklists {
                if !document.disabledDomainsInLists.isEmpty {
                    groups[index].disabledDomains = canonicalNames(document.disabledDomainsInLists)
                }
                if !document.disabledHostNamesInLists.isEmpty {
                    groups[index].disabledHosts = canonicalNames(document.disabledHostNamesInLists)
                }
                if !document.disabledIPAddressRangesInLists.isEmpty { groups[index].disabledIPRanges = document.disabledIPAddressRangesInLists }
            }
        } else if !(document.disabledDomainsInLists + document.disabledHostNamesInLists + document.disabledIPAddressRangesInLists).isEmpty {
            findings.add(
                .lossy, path: "disabledDomainsInLists", key: "disabledDomainsInLists",
                "disabled blocklist entries were dropped because the backup has no blocklist group to apply them to")
        }
    }

    /// What only our own keys say about a group: the profiles it is off in, and the names a blocklist leaves out.
    private mutating func applyExtension(to groups: inout [RuleGroup], profileIDs: Set<String>) {
        for (id, switchedOff) in (document.cloneExtension?.groupsDisabledInProfiles ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let index = groups.firstIndex(where: { $0.id == id }) else {
                findings.add(
                    .lossy, path: "\(LSBackupKeys.cloneTopLevel).groupsDisabledInProfiles", key: id,
                    "the extension switches group \"\(id)\" off in some profiles, but the backup has no such group; dropped")
                continue
            }
            let known = switchedOff.filter { profileIDs.contains($0) }
            if known.count != switchedOff.count {
                findings.add(
                    .lossy, path: "\(LSBackupKeys.cloneTopLevel).groupsDisabledInProfiles", key: id,
                    "group \"\(id)\" is switched off in profile(s) that are not in the backup; those were dropped")
            }
            if !known.isEmpty { groups[index].disabledInProfiles = Array(Set(known)).sorted() }
        }
        for (id, exceptions) in (document.cloneExtension?.listExceptions ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let index = groups.firstIndex(where: { $0.id == id && $0.isBlocklist }) else {
                findings.add(
                    .lossy, path: "\(LSBackupKeys.cloneTopLevel).listExceptions", key: id,
                    "the extension has exceptions for blocklist \"\(id)\", but the backup has no such list; dropped")
                continue
            }
            groups[index].exceptions = exceptions
        }
    }

    private mutating func noteIgnored() {
        if !document.globalDefaults.isEmpty {
            findings.add(
                .note, path: "globalDefaults", key: "globalDefaults",
                "\(document.globalDefaults.count) global default key(s) are returned unchanged; "
                    + "OpenConnection does not interpret Little Snitch's setting names")
        }
        if document.blocklistStatistics != nil {
            findings.add(.lossy, path: "blocklistStatistics", key: "blocklistStatistics", "blocklist usage statistics are not kept")
        }
        if !document.codeRequirements.isEmptyContainer {
            findings.add(
                .lossy, path: "codeRequirements", key: "codeRequirements",
                "stored code requirements (application change protection data) have an unknown shape and are not kept")
        }
        if !document.lastSeenExecutableByCodeIdentifier.isEmptyContainer {
            findings.add(.lossy, path: "lastSeenExecutableByCodeIdentifier", key: "lastSeenExecutableByCodeIdentifier", "last-seen executables are not kept")
        }
        if !document.developerTeamNames.isEmptyContainer {
            findings.add(.lossy, path: "developerTeamNames", key: "developerTeamNames", "developer team names are not kept")
        }
        if !document.knownNEs.isEmpty { findings.add(.lossy, path: "knownNEs", key: "knownNEs", "the list of known network extensions is not kept") }
        if document.massDeploymentLicenseKey != nil || document.massDeploymentLicenseOwner != nil {
            findings.add(.lossy, path: "massDeploymentLicenseKey", key: "massDeploymentLicenseKey", "mass-deployment license data is never imported")
        }
        if document.factoryRuleSetVersion != 0 {
            findings.add(
                .metadata, path: "factoryRuleSetVersion", key: "factoryRuleSetVersion",
                "factory rule set version \(document.factoryRuleSetVersion) is not kept (OpenConnection has no factory rules)")
        }
        if let users = options.userMapping, !users.isEmpty {
            findings.add(.note, path: "users", key: "users", "user mapping applied: rules of users that are not in the mapping were not restored")
        }
    }

    private func canonicalNames(_ names: [String]) -> [String] {
        names.compactMap { HostnameNormalizer.aceName($0, trailingDot: .significant) ?? $0.lowercased() }
    }

    /// The values of `silentModeChange` are not known, so this reading is an assumption.
    private mutating func interpretSilentMode(_ value: JSONValue?, path: String) -> OperationMode? {
        guard let value, value != .null else { return nil }
        var mode: OperationMode?
        switch value {
        case .string(let word):
            let w = word.lowercased()
            if w.contains("allow") {
                mode = .silentAllow
            } else if w.contains("deny") {
                mode = .silentDeny
            } else if ["none", "off", "ask", "interactive", "unchanged", "disabled", "no"].contains(w) {
                mode = .interactive
            }
        case .number(let text):
            switch text {
            case "0": mode = .interactive
            case "1": mode = .silentAllow
            case "2": mode = .silentDeny
            default: break
            }
        case .bool(let flag): if !flag { mode = .interactive }
        default: break
        }
        if mode != nil {
            findings.add(
                .assumption, path: path, key: "silentModeChange", scope: "silentModeChange",
                "silentModeChange was read as the operation mode (allow, deny or interactive); its values are a guess")
        } else {
            findings.add(
                .unsupported, path: path, key: "silentModeChange", scope: "silentModeChange.unknown",
                "silentModeChange has a value this codec cannot interpret; the interactive mode was kept")
        }
        return mode
    }

    // MARK: One rule

    static func derivedID(_ rule: Rule) throws -> String {
        var canonical = rule
        canonical.id = ""
        canonical.enabled = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try RuleIdentity.id(prefix: "lsbackup-") { try encoder.encode(canonical) }
    }

    private mutating func skip(_ path: String, _ key: String?, _ reason: String) -> Rule? { skip(.omittedRule, path, key, reason) }
    private mutating func skip(_ kind: LSBackupFinding.Kind, _ path: String, _ key: String?, _ reason: String) -> Rule? {
        findings.add(kind, path: path, key: key, scope: "skip.\(kind.rawValue).\(key ?? "").\(reason)", "rule left out: \(reason)", ruleSkipped: true)
        return nil
    }

    private mutating func map(_ source: LSBackupRule, path: String, groupIDs: Set<String>, profileIDs: Set<String>) -> Rule? {
        if let problem = source.problems.first { return skip(path, nil, problem) }

        // Owner.
        var userID: UInt32?
        if let uid = source.uid {
            guard let local = UInt32(exactly: uid) else { return skip(path, "uid", "uid \(uid) is not a valid user ID") }
            if let mapping = options.userMapping {
                guard let mapped = mapping[local] else { return skip(.note, path, "uid", "its owner (uid \(uid)) is not in the user mapping") }
                userID = mapped
            } else {
                userID = local
            }
        } else if let owner = source.owner, owner != 1 {
            return skip(path, "owner", "owner scope \(owner) has no user ID, so the user it stands for cannot be told")
        } else if let word = source.ownerWord {
            if ["anyone", "any", "all", "everyone", "allusers"].contains(word.lowercased().filter { $0.isLetter }) {
            } else {
                return skip(path, "owner", "owner \"\(word)\" has no user ID, so the user it stands for cannot be told")
            }
        } else if source.owner == nil {
            findings.add(.assumption, path: path, key: "owner", scope: "owner.missing", "a rule with neither owner nor uid was read as belonging to every user")
        }

        // Action.
        var action = Action.ask
        var presentation: PresentationKind?
        switch source.action {
        case .allow: action = .allow
        case .deny: action = .deny
        case .ask: action = .ask
        case .hideFromMonitor:
            presentation = .hideFromMonitor
            action = .allow
        case .notify:
            presentation = .notify
            action = .allow
        case .playSound:
            presentation = .playSound
            action = .allow
        case .none: return skip(.unsupported, path, "action", "action None has no counterpart in OpenConnection")
        }

        // Endpoint.
        let destination: Destination
        switch source.remote {
        case .any: destination = Destination(.any)
        case .localNet: destination = Destination(.localNetwork)
        case .multicast: destination = Destination(.multicast)
        case .broadcast: destination = Destination(.broadcast)
        case .bonjour: destination = Destination(.bonjour)
        case .bpf: return skip(.unsupported, path, "remote", "a BPF target has no destination in OpenConnection")
        case .list: return skip(.unsupported, path, "remote-list", "a list endpoint (remote-list) has an unknown shape")
        case .hosts(let names), .domains(let names):
            var canonical: [String] = []
            for name in names {
                guard let ace = HostnameNormalizer.aceName(name, trailingDot: .significant), IPAddress(ace) == nil else {
                    return skip(path, "remote", "\"\(name)\" is not an acceptable hostname")
                }
                canonical.append(ace)
            }
            guard !canonical.isEmpty else { return skip(path, "remote", "empty hostname list") }
            var isDomain = false
            if case .domains = source.remote { isDomain = true }
            var named = Destination(isDomain ? .domain : .host)
            let unique = Array(Set(canonical)).sorted()
            if unique.count != canonical.count {
                findings.add(.duplicate, path: path, key: "remote", scope: "dupnames", "repeated names in a list were merged")
            }
            if unique.count == 1 { named.value = unique[0] } else { named.values = unique }
            destination = named
        case .addresses(let entries):
            var specs: [String] = []
            for entry in entries {
                guard (try? LSRulesSyntax.parseSpecification(entry)) != nil else {
                    return skip(path, "remote-addresses", "\"\(entry)\" is not an address or range")
                }
                specs.append(entry)
            }
            guard let set = try? IPAddressSet(specs) else { return skip(path, "remote-addresses", "empty address list") }
            destination = LSRulesImporter.addressDestination(LSRulesSyntax.intervalStrings(set) ?? specs)
        }

        var rule = Rule(id: "", action: action, priority: source.priority, destination: destination)
        rule.presentation = presentation
        rule.userID = userID
        rule.enabled = source.disabled ? false : nil
        switch source.direction {
        case .incoming: rule.direction = .incoming
        case .outgoing: rule.direction = .outgoing
        case .both: rule.direction = nil
        }
        if presentation != nil, source.action != .hideFromMonitor {
            switch source.notificationActionCondition ?? 0 {
            case 1: rule.notificationCondition = .allowedOnly
            case 2: rule.notificationCondition = .deniedOnly
            default: break
            }
            if source.notificationActionCondition != nil {
                findings.add(
                    .assumption, path: path, key: "notificationActionCondition", scope: "notifcond",
                    "notificationActionCondition 1 and 2 were read as allowed only and denied only (the values are a guess)")
            }
        }

        // Processes.
        if let text = source.process {
            guard ExecutableIdentifyingProperty.valid(text) else { return skip(path, "process", "\"\(text)\" is not a valid executable identifying property") }
            rule.process = LSRulesImporter.pattern(text)
        }
        if let text = source.via {
            guard ExecutableIdentifyingProperty.valid(text) else { return skip(path, "via", "\"\(text)\" is not a valid executable identifying property") }
            rule.helper = LSRulesImporter.pattern(text)
        }
        if source.requiresTrustedSignatureForAnyProcess == true {
            if source.process == nil {
                rule.process = IdentityPattern(requireTrustedSignature: true)
            } else {
                rule.process?.requireTrustedSignature = true
                findings.add(
                    .note, path: path, key: "requiresTrustedSignatureForAnyProcess", scope: "trustedWithProcess",
                    "the trusted-signature flag appeared together with a process; it was applied to that process")
            }
        }
        if let exact = source.cloneProcess { rule.process = exact }
        if let exact = source.cloneHelper { rule.helper = exact }
        if source.cloneRequiresLocalIdentityBaseline == true { rule.requiresLocalIdentityBaseline = true }

        // Ports and protocol.
        if let text = source.ports {
            do {
                if let ranges = try LSRulesSyntax.parsePorts(text) {
                    if ranges.count == 1, ranges[0].lower == 0, ranges[0].upper == 65535 {
                        findings.add(.normalized, path: path, key: "ports", scope: "ports.full", "0-65535 was read as any port")
                    } else {
                        rule.ports = ranges.map { PortRange($0.lower, $0.upper) }
                    }
                }
            } catch { return skip(path, "ports", "ports \"\(text)\": \(error)") }
        }
        if let number = source.protocolNumber, number != 0 {
            guard let value = UInt32(exactly: number), VendorValueLimits.protocolNumberRange.contains(value) else {
                return skip(path, "protocol", "protocol \(number) is outside 1...255")
            }
            switch value {
            case 1: rule.transport = .icmp
            case 6: rule.transport = .tcp
            case 17: rule.transport = .udp
            default:
                rule.transport = .other
                rule.protocolNumber = value
            }
        }

        // Lifetime.
        switch source.lifetime {
        case 0: break
        case 2:
            guard let deadline = source.expiryDate else { return skip(path, "expiryDate", "lifetime 2 (until expiry date) without an expiry date") }
            if deadline < options.now {
                return skip(.sweptTemporary, path, "expiryDate", "it has expired (\(deadline))")
            }
            rule.lifetime = Lifetime(.untilDate, deadline: deadline)
        case 1, 3, 4, 5:
            let kind = LifetimeKind(vendorStoredValue: source.lifetime)!
            return skip(
                .sweptTemporary, path, "lifetime",
                "lifetime \(source.lifetime) (\(kind.rawValue)) is tied to a process, login session or boot that no longer exists"
            )
        default: return skip(.unsupported, path, "lifetime", "unknown lifetime value \(source.lifetime)")
        }
        if source.lifetime != 2, source.expiryDate != nil {
            findings.add(.note, path: path, key: "expiryDate", scope: "expiry.ignored", "an expiry date on a rule whose lifetime is not 2 was ignored")
        }

        if !source.approved { rule.isApproved = false }
        rule.notes = source.notes?.isEmpty == false ? source.notes : nil

        // Group and profile.
        if let group = source.group {
            if groupIDs.contains(group) {
                rule.groupID = group
            } else {
                findings.add(
                    .lossy, path: path, key: "group", scope: "group.unknown",
                    "the rule names group \"\(group)\", which is not in the backup; imported without a group")
            }
        }
        if let profile = source.profile {
            guard profileIDs.contains(profile) else {
                return skip(path, "profile", "it names profile \"\(profile)\", which is not in the backup (importing it would apply it in every profile)")
            }
            rule.profileID = profile
        }

        // Fields OpenConnection does not keep.
        if source.customName != nil {
            findings.add(
                .lossy, path: path, key: "customName", scope: "rules.customName",
                "the rule's custom name has no field in OpenConnection and was dropped")
        }
        if source.logging != 0 {
            findings.add(.lossy, path: path, key: "logging", scope: "rules.logging", "the per-rule logging setting (on/off) has no counterpart and was dropped")
        }
        if source.overrideDueToCodeSignatureIssue {
            findings.add(
                .lossy, path: path, key: "overrideDueToCodeSignatureIssue", scope: "rules.override",
                "the code-signature-issue override flag has no counterpart and was dropped")
        }
        if source.hidden {
            findings.add(
                .lossy, path: path, key: "hidden", scope: "rules.hidden",
                "the \"hidden\" flag (rule not shown in the rule list) has no counterpart and was dropped")
        }
        if source.soundIdentifier != nil, source.action == .playSound {
            findings.add(.lossy, path: path, key: "soundIdentifier", scope: "rules.sound", "the sound name has no counterpart and was dropped")
        }
        for (key, present) in [
            ("creationDate", source.creationDate != nil || source.modificationDate != nil), ("origin", source.origin != nil),
            ("lastUsed", source.lastUsed != nil || source.useCount != nil),
            ("factoryID", source.factoryID != 0 || source.factoryHelpText != nil), ("protected", source.isProtected),
            ("bundlePathHint", source.bundlePathHint != nil || source.viaBundlePathHint != nil)
        ] where present {
            let message: String
            switch key {
            case "creationDate": message = "creation and modification dates are not kept"
            case "origin": message = "the rule origin is not kept"
            case "lastUsed": message = "rule usage statistics (lastUsed, useCount) are not kept"
            case "factoryID": message = "factory markers (factoryID, factoryHelpText) are not kept; factory rules were imported as ordinary rules"
            case "protected": message = "the protected flag is not kept"
            default: message = "bundle path hints are not kept"
            }
            findings.add(.metadata, path: path, key: key, scope: "meta.\(key)", message)
        }
        return rule
    }

    // MARK: Validation

    /// Validates the whole configuration. If that fails, the offending rules are found one by one, left out and reported.
    private mutating func validateOrDropBadRules(_ configuration: inout Configuration) throws {
        do {
            try configuration.validate()
            return
        } catch {}
        let groups = configuration.policy.groups ?? []
        let profiles = Set(configuration.profiles.map(\.id))
        var kept: [Rule] = []
        for rule in configuration.policy.rules {
            do {
                _ = try PolicyValidator.validate(Policy(rules: [rule], groups: groups))
                if let id = rule.profileID, !profiles.contains(id) { throw PolicyError.invalid("Unknown profile") }
                kept.append(rule)
            } catch {
                findings.add(
                    .omittedRule, path: "rule \(rule.id)", key: nil, scope: "invalid.\(error)", "rule left out: OpenConnection rejects it (\(error))",
                    ruleSkipped: true)
            }
        }
        configuration.policy.rules = RuleList(kept)
        do { try configuration.validate() } catch { throw LSBackupError.invalid("The backup does not give a valid configuration: \(error)") }
    }
}

extension JSONValue {
    /// True for an empty object or array (or null): nothing worth reporting as dropped.
    var isEmptyContainer: Bool {
        switch self {
        case .object(let members): members.isEmpty
        case .array(let items): items.isEmpty
        case .null: true
        default: false
        }
    }
}
