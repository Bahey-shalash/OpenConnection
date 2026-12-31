import Foundation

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

/// A list exception as the extension writes it, with its date in ISO 8601 like every other date of the backup.
struct BackupListException: Encodable {
    let id: String
    let name: String
    let includesSubdomains: Bool?
    let profiles: [String]?
    let expiresAt: String?
    init(_ exception: ListException) {
        id = exception.id
        name = exception.name
        includesSubdomains = exception.includesSubdomains
        profiles = exception.profiles
        expiresAt = exception.expiresAt.map { $0.formatted(.iso8601) }
    }
}
