import Foundation

/// Tolerant reader: strict JSON syntax (via `StrictJSON`), then a lenient walk over the tree. Unknown keys, values of
/// the wrong type and unspecified enum spellings are recorded in the findings instead of failing the read. Only a
/// document that is not an object, or has none of the known top-level keys, is refused. Original code.
struct LSBackupReader {
    var findings = LSBackupFindings()
    var versionMismatch: LSBackupVersionMismatch?
    private let dates = ISO8601DateFormatter()
    private let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let topKeys = Set(LSBackupKeys.topLevel).union([LSBackupKeys.cloneTopLevel])
    private static let ruleKeys = Set(LSBackupKeys.rule).union([
        LSBackupKeys.cloneRuleID, LSBackupKeys.cloneRuleBaseline, LSBackupKeys.cloneRuleProcess, LSBackupKeys.cloneRuleHelper
    ])
    private static let groupKeys: Set<String> = ["userProvidedName", "userProvidedDescription", "factoryName", "factoryDescription", "isActive", "isBlocklist"]
    /// Group keys named in the spec (section 4) and the NSCoder evidence that carry subscription and bookkeeping state.
    private static let groupStateKeys: Set<String> = [
        "type", "creationDate", "loadFromURL", "redirectedToURL", "updateInterval", "updateStatus", "lastSuccessfulUpdate", "lastFailedUpdate",
        "lastUpdateError", "lastUpdateInvalidDomainsCount", "lastModifyingUpdate", "lastModifyingUpdateModification", "lastModifyingUpdateRulesAddedCount",
        "lastModifyingUpdateRulesRemovedCount", "lastModifyingUpdateCachingIdentifier", "featuredBlocklistUUID", "disableNewAllowRules", "denyDisableRules",
        "wasBlocklistOnLastUpdate"
    ]
    private static let profileKeys: Set<String> = [
        "name", "silentModeChange", "ruleGroupsToActivate", "ruleGroupsToDeactivate", "dnsEncryptionExceptions", "x-openconnection-mode",
        "x-openconnection-priority"
    ]

    // MARK: Value helpers

    private mutating func object(_ value: JSONValue?, path: String, what: String) -> [String: JSONValue]? {
        guard let value else { return nil }
        guard case .object(let members) = value else {
            findings.add(.wrongType, path: path, "\(what) must be an object, found \(value.kindName); ignored")
            return nil
        }
        return members
    }
    private mutating func checkKeys(_ object: [String: JSONValue], known: Set<String>, path: String, scope: String, mappedElsewhere: Set<String> = []) {
        for key in object.keys.sorted() where !known.contains(key) && !mappedElsewhere.contains(key) {
            findings.add(
                .unknownKey, path: path.isEmpty ? key : path + "." + key, key: key, scope: scope + "." + key,
                "\"\(key)\" is not a key of this part of the format as far as the spec records; ignored")
        }
    }
    private mutating func string(_ o: [String: JSONValue], _ key: String, path: String, scope: String) -> String? {
        guard let value = o[key] else { return nil }
        if case .string(let text) = value { return text }
        findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "must be a string, found \(value.kindName); ignored")
        return nil
    }
    static func integer(_ value: JSONValue) -> Int? {
        guard case .number(let text) = value else { return nil }
        if let integer = Int(text) { return integer }
        if let double = Double(text), double == double.rounded(), abs(double) < 9e15 { return Int(double) }
        return nil
    }
    private mutating func int(_ o: [String: JSONValue], _ key: String, path: String, scope: String) -> Int? {
        guard let value = o[key] else { return nil }
        if let integer = Self.integer(value) { return integer }
        findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "must be an integer, found \(value.kindName); ignored")
        return nil
    }
    private mutating func bool(_ o: [String: JSONValue], _ key: String, path: String, scope: String) -> Bool? {
        guard let value = o[key] else { return nil }
        if case .bool(let flag) = value { return flag }
        findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "must be a boolean, found \(value.kindName); ignored")
        return nil
    }
    private mutating func strings(_ value: JSONValue?, path: String, scope: String) -> [String] {
        guard let value else { return [] }
        guard case .array(let items) = value else {
            findings.add(.wrongType, path: path, "must be an array of strings, found \(value.kindName); ignored")
            return []
        }
        var result: [String] = []
        for (index, item) in items.enumerated() {
            if case .string(let text) = item {
                result.append(text)
            } else {
                findings.add(.wrongType, path: "\(path)[\(index)]", scope: scope, "entry must be a string, found \(item.kindName); ignored")
            }
        }
        return result
    }
    /// The years 1 to 9999. Any other is written to the disk in a form that cannot be read back, and the whole configuration is lost with it.
    private static let writtenYears = Date(timeIntervalSince1970: -62_135_596_800)..<Date(timeIntervalSince1970: 253_402_300_800)

    /// ISO 8601 text (the vendor's strategy). A number is read as seconds since 2001-01-01, which is what an encoder without
    /// the `.iso8601` strategy writes (guess, reported as an assumption).
    private mutating func date(_ o: [String: JSONValue], _ key: String, path: String, scope: String) -> Date? {
        guard let value = o[key] else { return nil }
        switch value {
        case .string(let text):
            if let parsed = dates.date(from: text) ?? fractionalDates.date(from: text), Self.writtenYears.contains(parsed) { return parsed }
            findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "\"\(text)\" is not an ISO 8601 date; ignored")
        case .number(let text):
            if let seconds = Double(text) {
                let date = Date(timeIntervalSinceReferenceDate: seconds)
                guard Self.writtenYears.contains(date) else {
                    findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "\(text) is not in the years 1 to 9999; ignored")
                    return nil
                }
                findings.add(
                    .assumption, path: path + "." + key, key: key, scope: scope + "." + key,
                    "a number was read as seconds since 2001-01-01 (the spec says dates are ISO 8601 strings)")
                return date
            }
        default:
            findings.add(
                .wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "must be an ISO 8601 date string, found \(value.kindName); ignored")
        }
        return nil
    }

    // MARK: Document

    mutating func document(_ json: JSONValue) throws -> LSBackupDocument {
        guard case .object(let top) = json else { throw LSBackupError.invalid("The top level of a backup must be a JSON object, found \(json.kindName).") }
        guard top.keys.contains(where: { LSBackupKeys.topLevel.contains($0) }) else {
            throw LSBackupError.invalid("This JSON object has none of the keys of a .lsbackup document (for example rules, groups, profiles, bundleVersion).")
        }
        checkKeys(top, known: Self.topKeys, path: "", scope: "")
        var document = LSBackupDocument()

        document.bundleVersion = int(top, "bundleVersion", path: "", scope: "")
        if let found = document.bundleVersion {
            if found != LSBackup.writerBundleVersion {
                versionMismatch = LSBackupVersionMismatch(found: found, expected: LSBackup.writerBundleVersion)
                findings.add(
                    .versionMismatch, path: "bundleVersion", key: "bundleVersion",
                    "written by build \(found), but this codec follows build \(LSBackup.writerBundleVersion) "
                        + "(\(found < LSBackup.writerBundleVersion ? "an older" : "a newer") writer); read as far as the known keys allow"
                )
            }
        } else {
            versionMismatch = LSBackupVersionMismatch(found: nil, expected: LSBackup.writerBundleVersion)
            findings.add(
                .versionMismatch, path: "bundleVersion", key: "bundleVersion",
                "the file has no bundleVersion (the writer's build number); this codec follows build \(LSBackup.writerBundleVersion)")
        }
        document.factoryRuleSetVersion = int(top, "factoryRuleSetVersion", path: "", scope: "") ?? 0

        if let value = top["rules"] {
            if case .array(let items) = value {
                document.rules.reserveCapacity(items.count)
                for (index, item) in items.enumerated() {
                    if let rule = rule(item, path: "rules[\(index)]") { document.rules.append(rule) }
                }
            } else {
                findings.add(.wrongType, path: "rules", key: "rules", "must be an array, found \(value.kindName); ignored")
            }
        }
        if let members = object(top["profiles"], path: "profiles", what: "profiles") {
            for id in members.keys.sorted() { if let p = profile(members[id]!, path: "profiles[\"\(id)\"]", scope: "profiles{}") { document.profiles[id] = p } }
        }
        if let value = top["noProfilePseudoProfile"], let p = profile(value, path: "noProfilePseudoProfile", scope: "noProfilePseudoProfile") {
            document.noProfilePseudoProfile = p
        }
        if let members = object(top["groups"], path: "groups", what: "groups") {
            for id in members.keys.sorted() { if let g = group(members[id]!, path: "groups[\"\(id)\"]") { document.groups[id] = g } }
        }
        if let value = top["networkTriggers"] {
            if case .array(let items) = value {
                for (index, item) in items.enumerated() {
                    if let trigger = trigger(item, path: "networkTriggers[\(index)]") { document.networkTriggers.append(trigger) }
                }
            } else {
                findings.add(.wrongType, path: "networkTriggers", key: "networkTriggers", "must be an array, found \(value.kindName); ignored")
            }
        }
        if let value = top["codeRequirements"] { document.codeRequirements = value }
        if let value = top["lastSeenExecutableByCodeIdentifier"] { document.lastSeenExecutableByCodeIdentifier = value }
        if let value = top["developerTeamNames"] { document.developerTeamNames = value }
        document.defaultProfile = string(top, "defaultProfile", path: "", scope: "")
        if let members = object(top["globalDefaults"], path: "globalDefaults", what: "globalDefaults") { document.globalDefaults = members }
        if let value = top["users"] {
            if case .array(let items) = value {
                for (index, item) in items.enumerated() { if let user = user(item, path: "users[\(index)]") { document.users.append(user) } }
            } else {
                findings.add(.wrongType, path: "users", key: "users", "must be an array, found \(value.kindName); ignored")
            }
        }
        document.disabledDomainsInLists = strings(top["disabledDomainsInLists"], path: "disabledDomainsInLists", scope: "disabledDomainsInLists[]")
        document.disabledHostNamesInLists = strings(top["disabledHostNamesInLists"], path: "disabledHostNamesInLists", scope: "disabledHostNamesInLists[]")
        document.disabledIPAddressRangesInLists = strings(
            top["disabledIPAddressRangesInLists"], path: "disabledIPAddressRangesInLists", scope: "disabledIPAddressRangesInLists[]")
        document.statisticsModelCreationDate = int(top, "statisticsModelCreationDate", path: "", scope: "")
        document.blocklistStatistics = top["blocklistStatistics"]
        if let value = top["knownNEs"] {
            if case .array(let items) = value {
                document.knownNEs = items
            } else {
                findings.add(.wrongType, path: "knownNEs", key: "knownNEs", "must be an array, found \(value.kindName); ignored")
            }
        }
        document.massDeploymentLicenseKey = string(top, "massDeploymentLicenseKey", path: "", scope: "")
        document.massDeploymentLicenseOwner = string(top, "massDeploymentLicenseOwner", path: "", scope: "")
        if let members = object(top[LSBackupKeys.cloneTopLevel], path: LSBackupKeys.cloneTopLevel, what: "the clone extension") {
            var ext = LSBackupCloneExtension()
            if let word = string(members, "mode", path: LSBackupKeys.cloneTopLevel, scope: "ext") { ext.mode = OperationMode(rawValue: word) }
            ext.filterEnabled = bool(members, "filterEnabled", path: LSBackupKeys.cloneTopLevel, scope: "ext")
            if members["localNetworkAddresses"] != nil {
                ext.localNetworkAddresses = strings(
                    members["localNetworkAddresses"], path: LSBackupKeys.cloneTopLevel + ".localNetworkAddresses", scope: "ext.localNetworkAddresses[]")
            }
            if members["broadcastAddresses"] != nil {
                ext.broadcastAddresses = strings(
                    members["broadcastAddresses"], path: LSBackupKeys.cloneTopLevel + ".broadcastAddresses", scope: "ext.broadcastAddresses[]")
            }
            if let table = object(members["groupsDisabledInProfiles"], path: LSBackupKeys.cloneTopLevel + ".groupsDisabledInProfiles", what: "the table") {
                var result: [String: [String]] = [:]
                for (group, value) in table {
                    let path = LSBackupKeys.cloneTopLevel + ".groupsDisabledInProfiles." + group
                    let profiles = strings(value, path: path, scope: "ext.groupsDisabledInProfiles[]")
                    if !profiles.isEmpty { result[group] = profiles }
                }
                ext.groupsDisabledInProfiles = result.isEmpty ? nil : result
            }
            ext.listExceptions = listExceptions(members["listExceptions"])
            ext.disabledEntries = disabledEntries(members["disabledEntries"])
            document.cloneExtension = ext
        }
        return document
    }

    /// The names each blocklist leaves out. An entry without an ID or a name, or whose date or profiles cannot be read, is left out: read
    /// without them it would unblock more than was saved.
    private mutating func listExceptions(_ value: JSONValue?) -> [String: [ListException]]? {
        let root = LSBackupKeys.cloneTopLevel + ".listExceptions"
        guard let table = object(value, path: root, what: "the table") else { return nil }
        var result: [String: [ListException]] = [:]
        for (group, value) in table {
            guard case .array(let items) = value else {
                findings.add(.wrongType, path: "\(root).\(group)", "must be an array, found \(value.kindName); ignored")
                continue
            }
            for (index, item) in items.enumerated() {
                let path = "\(root).\(group)[\(index)]"
                guard let o = object(item, path: path, what: "a list exception") else { continue }
                let scope = "ext.listExceptions[]"
                let expiry = date(o, "expiresAt", path: path, scope: scope)
                let profiles = o["profiles"] == nil ? nil : strings(o["profiles"], path: path + ".profiles", scope: scope + ".profiles[]")
                guard let id = string(o, "id", path: path, scope: scope), let name = string(o, "name", path: path, scope: scope),
                    (expiry == nil) == (o["expiresAt"] == nil), profiles?.isEmpty != true
                else {
                    findings.add(.lossy, path: path, key: "listExceptions", "the list exception is incomplete and was dropped, so the name is blocked again")
                    continue
                }
                let subdomains = bool(o, "includesSubdomains", path: path, scope: scope)
                result[group, default: []].append(ListException(id: id, name: name, includesSubdomains: subdomains, profiles: profiles, expiresAt: expiry))
            }
        }
        return result.isEmpty ? nil : result
    }

    /// What is switched off in each blocklist. Something that cannot be read switches nothing off: the names are blocked again.
    private mutating func disabledEntries(_ value: JSONValue?) -> [String: LSBackupDisabledEntries]? {
        let root = LSBackupKeys.cloneTopLevel + ".disabledEntries"
        return object(value, path: root, what: "the table").map { table in
            table.mapValues { value in
                if let entries = try? JSONDecoder().decode(LSBackupDisabledEntries.self, from: value.jsonData) { return entries }
                findings.add(.lossy, path: root, key: "disabledEntries", "what is switched off in a blocklist cannot be read, so it is blocked again")
                return LSBackupDisabledEntries(RuleGroup(id: ""))
            }
        }
    }

    // MARK: Groups, profiles, triggers, users

    private mutating func group(_ value: JSONValue, path: String) -> LSBackupGroup? {
        guard let o = object(value, path: path, what: "a group") else { return nil }
        checkKeys(o, known: Self.groupKeys, path: path, scope: "groups{}", mappedElsewhere: Self.groupStateKeys)
        var group = LSBackupGroup()
        group.userProvidedName = string(o, "userProvidedName", path: path, scope: "groups{}")
        group.userProvidedDescription = string(o, "userProvidedDescription", path: path, scope: "groups{}")
        group.factoryName = string(o, "factoryName", path: path, scope: "groups{}")
        group.factoryDescription = string(o, "factoryDescription", path: path, scope: "groups{}")
        group.isActive = bool(o, "isActive", path: path, scope: "groups{}")
        group.isBlocklist = bool(o, "isBlocklist", path: path, scope: "groups{}")
        group.unmappedKeys = o.keys.filter { Self.groupStateKeys.contains($0) }.sorted()
        return group
    }

    private mutating func profile(_ value: JSONValue, path: String, scope: String) -> LSBackupProfile? {
        guard let o = object(value, path: path, what: "a profile") else { return nil }
        checkKeys(o, known: Self.profileKeys, path: path, scope: scope)
        var profile = LSBackupProfile()
        profile.name = string(o, "name", path: path, scope: scope)
        profile.silentModeChange = o["silentModeChange"]
        profile.ruleGroupsToActivate = strings(o["ruleGroupsToActivate"], path: path + ".ruleGroupsToActivate", scope: scope + ".ruleGroupsToActivate[]")
        profile.ruleGroupsToDeactivate = strings(
            o["ruleGroupsToDeactivate"], path: path + ".ruleGroupsToDeactivate", scope: scope + ".ruleGroupsToDeactivate[]")
        profile.dnsEncryptionExceptions = o["dnsEncryptionExceptions"]
        if let word = string(o, "x-openconnection-mode", path: path, scope: scope) { profile.cloneMode = OperationMode(rawValue: word) }
        profile.clonePriority = int(o, "x-openconnection-priority", path: path, scope: scope)
        return profile
    }

    private static let triggerAliases: [(canonical: String, names: [String])] = [
        ("profile", ["profile", "profileID", "profileIdentifier"]), ("interfaceName", ["interfaceName", "interface"]),
        ("networkFingerprint", ["networkFingerprint", "fingerprint", "networkIdentifier"]), ("wifiSSID", ["wifiSSID", "ssid", "SSID", "networkName"]),
        ("vpnRemoteHostname", ["vpnRemoteHostname", "vpnHostname"]), ("router", ["x-openconnection-router"])
    ]

    private mutating func trigger(_ value: JSONValue, path: String) -> LSBackupNetworkTrigger? {
        guard let o = object(value, path: path, what: "a network trigger") else { return nil }
        checkKeys(o, known: Set(Self.triggerAliases.flatMap(\.names)), path: path, scope: "networkTriggers[]")
        func first(_ canonical: String, _ reader: inout LSBackupReader) -> String? {
            for name in Self.triggerAliases.first(where: { $0.canonical == canonical })!.names {
                if let text = reader.string(o, name, path: path, scope: "networkTriggers[]") { return text }
            }
            return nil
        }
        var trigger = LSBackupNetworkTrigger()
        trigger.profile = first("profile", &self)
        trigger.interfaceName = first("interfaceName", &self)
        trigger.networkFingerprint = first("networkFingerprint", &self)
        trigger.cloneRouterHardwareAddress = first("router", &self)
        trigger.wifiSSID = first("wifiSSID", &self)
        trigger.vpnRemoteHostname = first("vpnRemoteHostname", &self)
        return trigger
    }

    private mutating func user(_ value: JSONValue, path: String) -> LSBackupUser? {
        guard let o = object(value, path: path, what: "a user record") else { return nil }
        let uidNames = ["uid", "userID", "id"]
        let nameNames = ["name", "userName", "shortName"]
        let fullNames = ["fullName", "realName"]
        checkKeys(o, known: Set(uidNames + nameNames + fullNames), path: path, scope: "users[]")
        guard let uid = uidNames.lazy.compactMap({ o[$0].flatMap(Self.integer) }).first else {
            findings.add(.wrongType, path: path, scope: "users[]", "a user record without an integer uid cannot be used; ignored")
            return nil
        }
        var user = LSBackupUser(uid: uid)
        user.name = nameNames.lazy.compactMap { if case .string(let text)? = o[$0] { text } else { nil } }.first
        user.fullName = fullNames.lazy.compactMap { if case .string(let text)? = o[$0] { text } else { nil } }.first
        user.unmappedKeys = o.keys.filter { !(uidNames + nameNames + fullNames).contains($0) }.sorted()
        return user
    }

    // MARK: Rules

    private mutating func rule(_ value: JSONValue, path: String) -> LSBackupRule? {
        guard let o = object(value, path: path, what: "a rule") else {
            return nil
        }
        checkKeys(o, known: Self.ruleKeys, path: path, scope: "rules[]")
        let scope = "rules[]"
        var rule = LSBackupRule()
        rule.creationDate = date(o, "creationDate", path: path, scope: scope)
        rule.modificationDate = date(o, "modificationDate", path: path, scope: scope)
        if let raw = o["owner"] {
            if let integer = Self.integer(raw) {
                rule.owner = integer
            } else if case .string(let word) = raw {
                rule.ownerWord = word
            } else {
                findings.add(
                    .wrongType, path: path + ".owner", key: "owner", scope: scope + ".owner", "must be an integer or a word, found \(raw.kindName); ignored")
                rule.problems.append("unreadable owner")
            }
        }
        rule.uid = int(o, "uid", path: path, scope: scope)

        if let raw = o["action"] {
            if let integer = Self.integer(raw) {
                if let action = LSBackupAction(rawValue: integer) {
                    rule.action = action
                    findings.add(
                        .assumption, path: path + ".action", key: "action", scope: scope + ".action#int",
                        "action given as a number was read with the recovered raw values (None 0, Allow 1, Deny 2, Ask 3, HideFromMonitor 4, "
                            + "Notify 5, PlaySound 6)"
                    )
                } else {
                    rule.action = .none
                    rule.problems.append("unknown action \(integer)")
                }
            } else if case .string(let word) = raw {
                if let action = LSBackupAction(word: word) {
                    rule.action = action
                } else {
                    rule.action = .none
                    rule.problems.append("unknown action \"\(word)\"")
                }
            } else {
                rule.action = .none
                rule.problems.append("unreadable action")
            }
        } else {
            findings.add(.assumption, path: path, key: "action", scope: scope + ".action#missing", "no action key (the vendor always writes it); read as ask")
        }
        if let raw = o["notificationActionCondition"] {
            if let integer = Self.integer(raw), (0...2).contains(integer) {
                rule.notificationActionCondition = integer
            } else {
                findings.add(
                    .wrongType, path: path + ".notificationActionCondition", key: "notificationActionCondition", scope: scope + ".notificationActionCondition",
                    "expected 0, 1 or 2; ignored")
                rule.problems.append("unreadable notification condition")
            }
        }
        rule.soundIdentifier = string(o, "soundIdentifier", path: path, scope: scope)
        rule.bundlePathHint = string(o, "bundlePathHint", path: path, scope: scope)
        rule.process = string(o, "process", path: path, scope: scope)
        rule.via = string(o, "via", path: path, scope: scope)
        rule.viaBundlePathHint = string(o, "viaBundlePathHint", path: path, scope: scope)
        rule.customName = string(o, "customName", path: path, scope: scope)

        remote(o, into: &rule, path: path, scope: scope)

        if let word = string(o, "direction", path: path, scope: scope) {
            if let direction = LSBackupDirection(rawValue: word.lowercased()) {
                rule.direction = direction
            } else {
                rule.problems.append("unknown direction \"\(word)\"")
            }
        } else if let raw = o["direction"], let integer = Self.integer(raw) {
            switch integer {
            case 0: rule.direction = .incoming
            case 1: rule.direction = .outgoing
            case 2: rule.direction = .both
            default: rule.problems.append("unknown direction \(integer)")
            }
            findings.add(
                .assumption, path: path + ".direction", key: "direction", scope: scope + ".direction#int",
                "direction given as a number was read with the recovered raw values (Incoming 0, Outgoing 1, Both 2)")
        }
        if let raw = o["priority"] {
            if let integer = Self.integer(raw), (0...4).contains(integer) {
                rule.priority = integer
            } else if case .string(let word) = raw, let priority = Self.priority(word) {
                rule.priority = priority
            } else {
                findings.add(
                    .wrongType, path: path + ".priority", key: "priority", scope: scope + ".priority", "unknown priority value; the rule is not carried")
                rule.problems.append("unknown priority")
            }
        }
        rule.disabled = bool(o, "disabled", path: path, scope: scope) ?? false
        if let raw = o["ports"] {
            if case .string(let text) = raw {
                rule.ports = text
            } else if let integer = Self.integer(raw) {
                rule.ports = String(integer)
                findings.add(.assumption, path: path + ".ports", key: "ports", scope: scope + ".ports#int", "a single number was read as one port")
            } else {
                findings.add(.wrongType, path: path + ".ports", key: "ports", scope: scope + ".ports", "must be a string, found \(raw.kindName)")
                rule.problems.append("unreadable ports")
            }
        }
        if let raw = o["protocol"] {
            switch raw {
            case .string(let text):
                if let number = Int(text) {
                    rule.protocolNumber = number
                } else if let named = try? LSRulesSyntax.parseProtocol(text) {
                    rule.protocolNumber = Int(named)
                } else {
                    rule.problems.append("unknown protocol \"\(text)\"")
                }
            default:
                if let integer = Self.integer(raw) { rule.protocolNumber = integer } else { rule.problems.append("unreadable protocol") }
            }
        }
        if let raw = o["lifetime"] {
            if let integer = Self.integer(raw) {
                rule.lifetime = integer
            } else {
                findings.add(
                    .wrongType, path: path + ".lifetime", key: "lifetime", scope: scope + ".lifetime",
                    "must be an integer (LSRuleLifetime), found \(raw.kindName)")
                rule.problems.append("unreadable lifetime")
            }
        }
        rule.expiryDate = date(o, "expiryDate", path: path, scope: scope)
        rule.origin = int(o, "origin", path: path, scope: scope)
        rule.logging = int(o, "logging", path: path, scope: scope) ?? 0
        rule.factoryID = int(o, "factoryID", path: path, scope: scope) ?? 0
        rule.isProtected = bool(o, "protected", path: path, scope: scope) ?? false
        rule.approved = bool(o, "approved", path: path, scope: scope) ?? true
        rule.hidden = bool(o, "hidden", path: path, scope: scope) ?? false
        rule.overrideDueToCodeSignatureIssue = bool(o, "overrideDueToCodeSignatureIssue", path: path, scope: scope) ?? false
        rule.requiresTrustedSignatureForAnyProcess = bool(o, "requiresTrustedSignatureForAnyProcess", path: path, scope: scope)
        rule.factoryHelpText = string(o, "factoryHelpText", path: path, scope: scope)
        rule.notes = string(o, "notes", path: path, scope: scope)
        rule.group = string(o, "group", path: path, scope: scope)
        rule.profile = string(o, "profile", path: path, scope: scope)
        rule.lastUsed = int(o, "lastUsed", path: path, scope: scope)
        rule.useCount = int(o, "useCount", path: path, scope: scope)
        rule.cloneID = string(o, LSBackupKeys.cloneRuleID, path: path, scope: scope)
        rule.cloneRequiresLocalIdentityBaseline = bool(o, LSBackupKeys.cloneRuleBaseline, path: path, scope: scope)
        for (key, field) in [(LSBackupKeys.cloneRuleProcess, \LSBackupRule.cloneProcess), (LSBackupKeys.cloneRuleHelper, \.cloneHelper)] {
            guard let value = o[key] else { continue }
            rule[keyPath: field] = try? JSONDecoder().decode(IdentityPattern.self, from: value.jsonData)
            if rule[keyPath: field] == nil { rule.problems.append("unreadable \(key)") }
        }
        rule.problems += Self.unreadableLimits(o)
        return rule
    }

    /// What says for whom, where and whether a rule holds. Ignored like any other value of the wrong type, it would let the rule hold for more
    /// than was saved.
    private static func unreadableLimits(_ o: [String: JSONValue]) -> [String] {
        let words: Set = ["process", "via", "profile", "group", "direction"]
        let flags: Set = ["disabled", "approved", "requiresTrustedSignatureForAnyProcess", LSBackupKeys.cloneRuleBaseline]
        let numbers: Set = ["uid", "direction"]
        return o.keys.sorted().filter { key in
            guard let value = o[key], words.contains(key) || flags.contains(key) || numbers.contains(key) else { return false }
            switch value {
            case .string: return !words.contains(key)
            case .bool: return !flags.contains(key)
            default: return !numbers.contains(key) || integer(value) == nil
            }
        }.map { "unreadable \($0)" }
    }

    /// Case-, hyphen- and underscore-insensitive.
    static func priority(_ word: String) -> Int? {
        switch word.lowercased().filter({ $0.isLetter }) {
        case "regular", "normal": 0
        case "high": 1
        case "extrahigh": 2
        case "internal": 3
        case "internalhigh": 4
        default: nil
        }
    }

    private mutating func remote(_ o: [String: JSONValue], into rule: inout LSBackupRule, path: String, scope: String) {
        let listKeys = ["remote-hosts", "remote-domains", "remote-addresses"].filter { o[$0] != nil }
        func names(_ key: String) -> [String]? {
            switch o[key]! {
            case .array(let items):
                var result: [String] = []
                for item in items {
                    guard case .string(let text) = item else { return nil }
                    result.append(text)
                }
                return result
            case .string(let text): return key == "remote-addresses" ? text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : [text]
            default: return nil
            }
        }
        if listKeys.count > 1 {
            rule.problems.append("more than one remote list key (\(listKeys.joined(separator: ", ")))")
            return
        }
        if let key = listKeys.first {
            guard let list = names(key) else {
                findings.add(.wrongType, path: path + "." + key, key: key, scope: scope + "." + key, "must be an array of strings")
                rule.problems.append("unreadable \(key)")
                return
            }
            switch key {
            case "remote-hosts": rule.remote = .hosts(list)
            case "remote-domains": rule.remote = .domains(list)
            default: rule.remote = .addresses(list)
            }
            if case .string? = o[key] {
                findings.add(
                    .assumption, path: path + "." + key, key: key, scope: scope + "." + key + "#string",
                    "a string was read as a list (the spec says these keys carry arrays)")
            }
            if let word = string(o, "remote", path: path, scope: scope), word != "any" { rule.problems.append("both remote \"\(word)\" and \(key)") }
            return
        }
        guard let word = string(o, "remote", path: path, scope: scope) else {
            if o["remote"] == nil {
                findings.add(.assumption, path: path, key: "remote", scope: scope + ".remote#missing", "no remote endpoint key; read as any")
            } else {
                rule.problems.append("unreadable remote")
            }
            return
        }
        switch word {
        case "any": rule.remote = .any
        case "local-net": rule.remote = .localNet
        case "multicast": rule.remote = .multicast
        case "broadcast": rule.remote = .broadcast
        case "bonjour": rule.remote = .bonjour
        case "bpf": rule.remote = .bpf
        case "list": rule.remote = .list(o["remote-list"])
        default: rule.problems.append("unknown remote \"\(word)\"")
        }
    }
}
