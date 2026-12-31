import Foundation

// Typed form of the vendor `.lsbackup` JSON document (Little Snitch 7.0 beta, build 8015).
//
// Source of truth: `private research notes`. The 21 top-level keys (section 3) and the 38 rule keys
// (section 4) are the evidenced names. Where the spec marks a shape as unknown (inner group, profile, network
// trigger and user fields, enum spelling), the types below carry the codec's *best guess*, labelled "guess" in the
// comments. The decoder (`LSBackupReader`) is tolerant of those; this writer follows the guess. Original code.

/// Spec section 4: the action enum. Our encoder writes the three `.lsrules` words for filter rules (the code is
/// shared with `.lsrules` export, so those spellings are likely) and a guess for the presentation actions.
public enum LSBackupAction: Equatable, Sendable {
    case none, allow, deny, ask, hideFromMonitor, notify, playSound
    /// Vendor raw values (private research notes): None 0, Allow 1, Deny 2, Ask 3, HideFromMonitor 4, Notify 5, PlaySound 6.
    public init?(rawValue: Int) {
        switch rawValue {
        case 0: self = .none
        case 1: self = .allow
        case 2: self = .deny
        case 3: self = .ask
        case 4: self = .hideFromMonitor
        case 5: self = .notify
        case 6: self = .playSound
        default: return nil
        }
    }
    /// Case-, hyphen- and underscore-insensitive.
    public init?(word: String) {
        switch word.lowercased().filter({ $0.isLetter }) {
        case "none": self = .none
        case "allow": self = .allow
        case "deny": self = .deny
        case "ask": self = .ask
        case "hidefrommonitor", "hide", "hidden": self = .hideFromMonitor
        case "notify", "notification": self = .notify
        case "playsound", "sound": self = .playSound
        default: return nil
        }
    }
    /// Spelling written by this codec (guess for the last three).
    var word: String {
        switch self {
        case .none: "none"
        case .allow: "allow"
        case .deny: "deny"
        case .ask: "ask"
        case .hideFromMonitor: "hide-from-monitor"
        case .notify: "notify"
        case .playSound: "play-sound"
        }
    }
}

public enum LSBackupDirection: String, Equatable, Sendable { case outgoing, incoming, both }

/// The endpoint of a rule (spec section 4, keys `remote`, `remote-hosts`, `remote-domains`, `remote-addresses`, `remote-list`).
public enum LSBackupRemote: Equatable, Sendable {
    case any, localNet, multicast, broadcast, bonjour
    /// Documented keyword, but the expression's key is not in the spec and the clone model has no BPF destination.
    case bpf
    /// `remote: "list"` with the content of `remote-list` (shape unknown, kept opaque).
    case list(JSONValue?)
    case hosts([String])
    case domains([String])
    /// Each entry an address or an inclusive `low-high` range (guess: an array, unlike `.lsrules`, where it is a string).
    case addresses([String])
}

/// One entry of `rules` (`LSRule`, spec section 4). Fields default to the value the vendor omits.
public struct LSBackupRule: Equatable, Sendable {
    public var creationDate: Date?
    public var modificationDate: Date?
    /// `userScope` raw value, written when it is 1 (guess: 1 means any user). Backup only.
    public var owner: Int?
    public var ownerWord: String?
    public var uid: Int?
    public var action: LSBackupAction = .ask
    /// Notify and sound rules only: 0 always (omitted), 1 allowed only, 2 denied only (guess).
    public var notificationActionCondition: Int?
    public var soundIdentifier: String?
    public var bundlePathHint: String?
    public var process: String?
    public var via: String?
    public var viaBundlePathHint: String?
    public var customName: String?
    public var remote: LSBackupRemote = .any
    public var direction: LSBackupDirection = .outgoing
    /// 0 regular, 1 high, 2 extra high, 3 internal, 4 internal high.
    public var priority: Int = 0
    public var disabled = false
    /// The rendered index set, for example `80,443,1000-2000`. nil means any port.
    public var ports: String?
    /// IP protocol number; nil means any.
    public var protocolNumber: Int?
    /// `LSRuleLifetime` raw value, see `LifetimeKind.vendorStoredValue`.
    public var lifetime = 0
    public var expiryDate: Date?
    public var origin: Int?
    public var logging = 0
    public var factoryID = 0
    public var isProtected = false
    /// The vendor writes `approved` only when it is false; a missing key means approved.
    public var approved = true
    public var hidden = false
    public var overrideDueToCodeSignatureIssue = false
    public var requiresTrustedSignatureForAnyProcess: Bool?
    public var factoryHelpText: String?
    public var notes: String?
    public var group: String?
    public var profile: String?
    public var lastUsed: Int?
    public var useCount: Int?
    /// Clone extension (never read by the vendor): the rule's OpenConnection ID.
    public var cloneID: String?
    /// Clone extension: the stricter local identity check, which `.lsbackup` cannot express.
    public var cloneRequiresLocalIdentityBaseline: Bool?
    /// Clone extension: the program and the helper exactly, where `process` and `via` cannot state them.
    public var cloneProcess: IdentityPattern?
    public var cloneHelper: IdentityPattern?
    /// Reasons the reader could not read a field faithfully (never written). The importer leaves such a rule out.
    public var problems: [String] = []
    public init() {}
}

/// `LSRuleGroup` in the dictionary `groups` (guess: keys taken from the NSCoder names in `private research notes`).
public struct LSBackupGroup: Equatable, Sendable {
    public var userProvidedName: String?
    public var userProvidedDescription: String?
    public var factoryName: String?
    public var factoryDescription: String?
    public var isActive: Bool?
    public var isBlocklist: Bool?
    /// Keys seen but not mapped (subscription state: `loadFromURL`, `updateInterval`, `lastSuccessfulUpdate`, ...).
    public var unmappedKeys: [String] = []
    public init(userProvidedName: String? = nil, userProvidedDescription: String? = nil, isActive: Bool? = nil, isBlocklist: Bool? = nil) {
        self.userProvidedName = userProvidedName
        self.userProvidedDescription = userProvidedDescription
        self.isActive = isActive
        self.isBlocklist = isBlocklist
    }
}

/// `LSProfile` (guess: only `name` is written; the other keys are read tolerantly).
public struct LSBackupProfile: Equatable, Sendable {
    public var name: String?
    /// How the profile changes silent mode (spec lists the key only). Read as a guess, see `LSBackupReader`.
    public var silentModeChange: JSONValue?
    public var ruleGroupsToActivate: [String] = []
    public var ruleGroupsToDeactivate: [String] = []
    public var dnsEncryptionExceptions: JSONValue?
    /// Clone extensions: operation mode word and priority.
    public var cloneMode: OperationMode?
    public var clonePriority: Int?
    public var unmappedKeys: [String] = []
    public init(name: String? = nil) { self.name = name }
}

/// One entry of `networkTriggers` (guess: `profile` plus our four network conditions).
public struct LSBackupNetworkTrigger: Equatable, Sendable {
    public var profile: String?
    public var interfaceName: String?
    public var networkFingerprint: String?
    /// `x-openconnection-router`, an extension key of ours: `NetworkMatch.routerHardwareAddress`.
    public var cloneRouterHardwareAddress: String?
    public var wifiSSID: String?
    public var vpnRemoteHostname: String?
    public var unmappedKeys: [String] = []
    public init(
        profile: String? = nil, interfaceName: String? = nil, networkFingerprint: String? = nil, wifiSSID: String? = nil, vpnRemoteHostname: String? = nil
    ) {
        self.profile = profile
        self.interfaceName = interfaceName
        self.networkFingerprint = networkFingerprint
        self.wifiSSID = wifiSSID
        self.vpnRemoteHostname = vpnRemoteHostname
    }
}

/// One entry of `users` (guess: `uid`, optional `name` and `fullName`).
public struct LSBackupUser: Equatable, Sendable {
    public var uid: Int
    public var name: String?
    public var fullName: String?
    public var unmappedKeys: [String] = []
    public init(uid: Int, name: String? = nil, fullName: String? = nil) {
        self.uid = uid
        self.name = name
        self.fullName = fullName
    }
}

/// Clone-only extension object (`x-openconnection`), written only when requested. It carries state `.lsbackup`
/// has no key for, so a restore into OpenConnection is lossless. The vendor ignores unknown keys when decoding
/// Codable data, but that was not verified, so the default export leaves it out.
public struct LSBackupCloneExtension: Equatable, Sendable {
    public var mode: OperationMode?
    public var filterEnabled: Bool?
    public var localNetworkAddresses: [String]?
    public var broadcastAddresses: [String]?
    /// Group ID to the profiles in which that group is switched off (`RuleGroup.disabledInProfiles`). nil when no group has any.
    public var groupsDisabledInProfiles: [String: [String]]?
    /// Group ID to the names that blocklist leaves out (`RuleGroup.exceptions`). nil when no group has any.
    public var listExceptions: [String: [ListException]]?
    /// Group ID to what is switched off in that blocklist. The backup has one such list for all blocklists: nil when it says it all.
    public var disabledEntries: [String: LSBackupDisabledEntries]?
    public init(
        mode: OperationMode? = nil, filterEnabled: Bool? = nil, localNetworkAddresses: [String]? = nil, broadcastAddresses: [String]? = nil,
        groupsDisabledInProfiles: [String: [String]]? = nil, listExceptions: [String: [ListException]]? = nil,
        disabledEntries: [String: LSBackupDisabledEntries]? = nil
    ) {
        self.mode = mode
        self.filterEnabled = filterEnabled
        self.localNetworkAddresses = localNetworkAddresses
        self.broadcastAddresses = broadcastAddresses
        self.groupsDisabledInProfiles = groupsDisabledInProfiles
        self.listExceptions = listExceptions
        self.disabledEntries = disabledEntries
    }
}

/// The entries of one blocklist that are switched off, sorted.
public struct LSBackupDisabledEntries: Codable, Equatable, Sendable {
    public var domains: [String]?
    public var hosts: [String]?
    public var ipRanges: [String]?
    init(_ group: RuleGroup) {
        func sorted(_ entries: [String]?) -> [String]? { entries?.isEmpty == false ? Array(Set(entries ?? [])).sorted() : nil }
        (domains, hosts, ipRanges) = (sorted(group.disabledDomains), sorted(group.disabledHosts), sorted(group.disabledIPRanges))
    }
}

/// The whole document (`LSDataModel`, spec section 3).
public struct LSBackupDocument: Equatable, Sendable {
    /// Writer's build number. nil when the file has none.
    public var bundleVersion: Int?
    public var factoryRuleSetVersion = 0
    public var rules: [LSBackupRule] = []
    public var profiles: [String: LSBackupProfile] = [:]
    public var noProfilePseudoProfile = LSBackupProfile(name: "No Profile")
    public var groups: [String: LSBackupGroup] = [:]
    public var networkTriggers: [LSBackupNetworkTrigger] = []
    /// Shapes not traced: kept opaque.
    public var codeRequirements: JSONValue = .object([:])
    public var lastSeenExecutableByCodeIdentifier: JSONValue = .object([:])
    public var developerTeamNames: JSONValue = .object([:])
    public var defaultProfile: String?
    public var globalDefaults: [String: JSONValue] = [:]
    public var users: [LSBackupUser] = []
    public var disabledDomainsInLists: [String] = []
    public var disabledHostNamesInLists: [String] = []
    public var disabledIPAddressRangesInLists: [String] = []
    public var statisticsModelCreationDate: Int?
    public var blocklistStatistics: JSONValue?
    public var knownNEs: [JSONValue] = []
    /// Decode only: never written by the vendor encoder.
    public var massDeploymentLicenseKey: String?
    public var massDeploymentLicenseOwner: String?
    public var cloneExtension: LSBackupCloneExtension?
    public init() {}
}

/// Key names, for tests and tools.
public enum LSBackupKeys {
    /// The 21 `LSDataModel` coding keys in declaration order (spec section 3).
    public static let topLevel = [
        "bundleVersion", "factoryRuleSetVersion", "rules", "profiles", "noProfilePseudoProfile", "groups", "networkTriggers",
        "codeRequirements", "lastSeenExecutableByCodeIdentifier", "developerTeamNames", "defaultProfile", "globalDefaults", "users",
        "disabledDomainsInLists", "disabledHostNamesInLists", "disabledIPAddressRangesInLists", "statisticsModelCreationDate", "blocklistStatistics",
        "knownNEs", "massDeploymentLicenseKey", "massDeploymentLicenseOwner"
    ]
    /// The 38 `LSRule` coding keys in declaration order (spec section 4).
    public static let rule = [
        "creationDate", "modificationDate", "owner", "uid", "action", "notificationActionCondition", "soundIdentifier", "bundlePathHint",
        "process", "via", "viaBundlePathHint", "customName", "remote", "remote-hosts", "remote-domains", "remote-addresses", "remote-list", "direction",
        "priority",
        "disabled", "ports", "protocol", "lifetime", "expiryDate", "origin", "logging", "factoryID", "protected", "approved", "hidden",
        "overrideDueToCodeSignatureIssue", "requiresTrustedSignatureForAnyProcess", "factoryHelpText", "notes", "group", "profile", "lastUsed", "useCount"
    ]
    /// Clone extension keys (never counted among the vendor's).
    public static let cloneTopLevel = "x-openconnection"
    public static let cloneRuleID = "x-openconnection-id"
    public static let cloneRuleBaseline = "x-openconnection-identity-baseline"
    public static let cloneRuleProcess = "x-openconnection-process"
    public static let cloneRuleHelper = "x-openconnection-helper"
    /// Stands in `process` or `via` for a program only our own keys can state. It fits no program, so for any other reader the rule is as good
    /// as left out and never applies to more than it should.
    public static let noProgram = "identifier.-/-"
}

// MARK: - Writing

struct BackupKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Encodes a parsed JSON tree (numbers keep their text: integers as Int64, everything else as Double).
struct OpaqueJSON: Encodable {
    var value: JSONValue
    init(_ value: JSONValue) { self.value = value }
    func encode(to encoder: Encoder) throws {
        switch value {
        case .null:
            var c = encoder.singleValueContainer()
            try c.encodeNil()
        case .bool(let flag):
            var c = encoder.singleValueContainer()
            try c.encode(flag)
        case .string(let text):
            var c = encoder.singleValueContainer()
            try c.encode(text)
        case .number(let text):
            var c = encoder.singleValueContainer()
            if let integer = Int64(text) {
                try c.encode(integer)
            } else if let double = Double(text), double.isFinite {
                try c.encode(double)
            } else {
                throw EncodingError.invalidValue(text, .init(codingPath: encoder.codingPath, debugDescription: "not a finite JSON number"))
            }
        case .array(let items):
            var c = encoder.unkeyedContainer()
            for item in items { try c.encode(OpaqueJSON(item)) }
        case .object(let members):
            var c = encoder.container(keyedBy: BackupKey.self)
            for (key, item) in members { try c.encode(OpaqueJSON(item), forKey: BackupKey(key)) }
        }
    }
}

extension LSBackupRule: Encodable {
    /// Spec section 4 write conditions, with `isCodingForBackup == true`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        func put<T: Encodable>(_ value: T?, _ key: String) throws { if let value { try c.encode(value, forKey: BackupKey(key)) } }
        try put(creationDate, "creationDate")
        try put(modificationDate, "modificationDate")
        try put(owner, "owner")
        try put(uid, "uid")
        try put(action.word, "action")
        if action == .notify || action == .playSound, let condition = notificationActionCondition, condition != 0 {
            try put(condition, "notificationActionCondition")
        }
        if action == .playSound { try put(soundIdentifier, "soundIdentifier") }
        try put(bundlePathHint, "bundlePathHint")
        try put(process, "process")
        try put(via, "via")
        try put(viaBundlePathHint, "viaBundlePathHint")
        try put(customName, "customName")
        switch remote {
        case .any: try put("any", "remote")
        case .localNet: try put("local-net", "remote")
        case .multicast: try put("multicast", "remote")
        case .broadcast: try put("broadcast", "remote")
        case .bonjour: try put("bonjour", "remote")
        case .bpf: try put("bpf", "remote")
        case .list(let content):
            try put("list", "remote")
            if let content { try c.encode(OpaqueJSON(content), forKey: BackupKey("remote-list")) }
        case .hosts(let names): try put(names, "remote-hosts")
        case .domains(let names): try put(names, "remote-domains")
        case .addresses(let entries): try put(entries, "remote-addresses")
        }
        if direction != .outgoing { try put(direction.rawValue, "direction") }
        if priority != 0 { try put(Self.priorityWord(priority), "priority") }
        if disabled { try put(true, "disabled") }
        try put(ports, "ports")
        if let number = protocolNumber, number != 0 { try put(Self.protocolWord(number), "protocol") }
        if lifetime != 0 { try put(lifetime, "lifetime") }
        try put(expiryDate, "expiryDate")
        try put(origin, "origin")
        if logging != 0 { try put(logging, "logging") }
        if factoryID != 0 { try put(factoryID, "factoryID") }
        if isProtected { try put(true, "protected") }
        if !approved { try put(false, "approved") }
        if hidden { try put(true, "hidden") }
        if overrideDueToCodeSignatureIssue { try put(true, "overrideDueToCodeSignatureIssue") }
        try put(requiresTrustedSignatureForAnyProcess, "requiresTrustedSignatureForAnyProcess")
        try put(factoryHelpText, "factoryHelpText")
        if let notes, !notes.isEmpty { try put(notes, "notes") }
        try put(group, "group")
        try put(profile, "profile")
        try put(lastUsed, "lastUsed")
        try put(useCount, "useCount")
        try put(cloneID, LSBackupKeys.cloneRuleID)
        try put(cloneRequiresLocalIdentityBaseline, LSBackupKeys.cloneRuleBaseline)
        try put(cloneProcess, LSBackupKeys.cloneRuleProcess)
        try put(cloneHelper, LSBackupKeys.cloneRuleHelper)
    }

    /// Guess for 2 to 4; "high" is the `.lsrules` word.
    static func priorityWord(_ priority: Int) -> String {
        switch priority {
        case 1: "high"
        case 2: "extra-high"
        case 3: "internal"
        case 4: "internal-high"
        default: String(priority)
        }
    }
    /// Spec: "icmp" (1), "tcp" (6), "udp" (17), else a decimal string.
    static func protocolWord(_ number: Int) -> String {
        switch number {
        case 1: "icmp"
        case 6: "tcp"
        case 17: "udp"
        default: String(number)
        }
    }
}

extension LSBackupGroup: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encodeIfPresent(userProvidedName, forKey: BackupKey("userProvidedName"))
        try c.encodeIfPresent(userProvidedDescription, forKey: BackupKey("userProvidedDescription"))
        try c.encodeIfPresent(factoryName, forKey: BackupKey("factoryName"))
        try c.encodeIfPresent(factoryDescription, forKey: BackupKey("factoryDescription"))
        try c.encodeIfPresent(isActive, forKey: BackupKey("isActive"))
        try c.encodeIfPresent(isBlocklist, forKey: BackupKey("isBlocklist"))
    }
}

extension LSBackupProfile: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encodeIfPresent(name, forKey: BackupKey("name"))
        if let silentModeChange { try c.encode(OpaqueJSON(silentModeChange), forKey: BackupKey("silentModeChange")) }
        if !ruleGroupsToActivate.isEmpty { try c.encode(ruleGroupsToActivate, forKey: BackupKey("ruleGroupsToActivate")) }
        if !ruleGroupsToDeactivate.isEmpty { try c.encode(ruleGroupsToDeactivate, forKey: BackupKey("ruleGroupsToDeactivate")) }
        if let dnsEncryptionExceptions { try c.encode(OpaqueJSON(dnsEncryptionExceptions), forKey: BackupKey("dnsEncryptionExceptions")) }
        try c.encodeIfPresent(cloneMode?.rawValue, forKey: BackupKey("x-openconnection-mode"))
        try c.encodeIfPresent(clonePriority, forKey: BackupKey("x-openconnection-priority"))
    }
}

extension LSBackupNetworkTrigger: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encodeIfPresent(profile, forKey: BackupKey("profile"))
        try c.encodeIfPresent(interfaceName, forKey: BackupKey("interfaceName"))
        try c.encodeIfPresent(networkFingerprint, forKey: BackupKey("networkFingerprint"))
        try c.encodeIfPresent(cloneRouterHardwareAddress, forKey: BackupKey("x-openconnection-router"))
        try c.encodeIfPresent(wifiSSID, forKey: BackupKey("wifiSSID"))
        try c.encodeIfPresent(vpnRemoteHostname, forKey: BackupKey("vpnRemoteHostname"))
    }
}

extension LSBackupUser: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encode(uid, forKey: BackupKey("uid"))
        try c.encodeIfPresent(name, forKey: BackupKey("name"))
        try c.encodeIfPresent(fullName, forKey: BackupKey("fullName"))
    }
}

extension LSBackupCloneExtension: Encodable {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encode(1, forKey: BackupKey("format"))
        try c.encodeIfPresent(mode?.rawValue, forKey: BackupKey("mode"))
        try c.encodeIfPresent(filterEnabled, forKey: BackupKey("filterEnabled"))
        try c.encodeIfPresent(localNetworkAddresses, forKey: BackupKey("localNetworkAddresses"))
        try c.encodeIfPresent(broadcastAddresses, forKey: BackupKey("broadcastAddresses"))
        try c.encodeIfPresent(groupsDisabledInProfiles, forKey: BackupKey("groupsDisabledInProfiles"))
        try c.encodeIfPresent(listExceptions?.mapValues { $0.map(BackupListException.init) }, forKey: BackupKey("listExceptions"))
        try c.encodeIfPresent(disabledEntries, forKey: BackupKey("disabledEntries"))
    }
}

extension LSBackupDocument: Encodable {
    /// Spec section 3 write conditions. Keys 19 and 20 (mass deployment) are decode only and never written.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: BackupKey.self)
        try c.encode(bundleVersion ?? LSBackup.writerBundleVersion, forKey: BackupKey("bundleVersion"))
        try c.encode(factoryRuleSetVersion, forKey: BackupKey("factoryRuleSetVersion"))
        try c.encode(rules, forKey: BackupKey("rules"))
        try c.encode(profiles, forKey: BackupKey("profiles"))
        try c.encode(noProfilePseudoProfile, forKey: BackupKey("noProfilePseudoProfile"))
        try c.encode(groups, forKey: BackupKey("groups"))
        try c.encode(networkTriggers, forKey: BackupKey("networkTriggers"))
        try c.encode(OpaqueJSON(codeRequirements), forKey: BackupKey("codeRequirements"))
        try c.encode(OpaqueJSON(lastSeenExecutableByCodeIdentifier), forKey: BackupKey("lastSeenExecutableByCodeIdentifier"))
        try c.encode(OpaqueJSON(developerTeamNames), forKey: BackupKey("developerTeamNames"))
        try c.encodeIfPresent(defaultProfile, forKey: BackupKey("defaultProfile"))
        try c.encode(globalDefaults.mapValues(OpaqueJSON.init), forKey: BackupKey("globalDefaults"))
        try c.encode(users, forKey: BackupKey("users"))
        try c.encode(disabledDomainsInLists, forKey: BackupKey("disabledDomainsInLists"))
        try c.encode(disabledHostNamesInLists, forKey: BackupKey("disabledHostNamesInLists"))
        try c.encode(disabledIPAddressRangesInLists, forKey: BackupKey("disabledIPAddressRangesInLists"))
        if let blocklistStatistics {
            try c.encode(statisticsModelCreationDate ?? 0, forKey: BackupKey("statisticsModelCreationDate"))
            try c.encode(OpaqueJSON(blocklistStatistics), forKey: BackupKey("blocklistStatistics"))
        }
        try c.encode(knownNEs.map(OpaqueJSON.init), forKey: BackupKey("knownNEs"))
        try c.encodeIfPresent(cloneExtension, forKey: BackupKey(LSBackupKeys.cloneTopLevel))
    }
}
