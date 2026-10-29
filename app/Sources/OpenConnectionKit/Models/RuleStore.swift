import Clocks
import FileSystemPort
import Foundation
import Observation
import PolicyCore
import PolicyWire

public struct RuleMetadata: Codable, Equatable, Sendable {
    public var createdAt: Date
    public var modifiedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int = 0
    public var approved: Bool = true
    public init(createdAt: Date, approved: Bool = true) {
        self.createdAt = createdAt
        modifiedAt = createdAt
        self.approved = approved
    }
}

public enum GroupKind: String, Codable, Sendable { case local, subscribed, imported, builtIn }
public struct GroupMetadata: Codable, Equatable, Sendable {
    public var name: String
    public var details: String = ""
    public var kind: GroupKind = .local
    public var subscriptionURL: String?
    public var lastChecked: Date?
    public var lastChanged: Date?
    public var lastError: String?
    public var disableNewAllowRules = false
    /// For `kind == .builtIn`: the shipped list this group was installed from (`BuiltInBlocklists.catalogue` id, file name stem).
    public var builtInID: String?
    public init(name: String, details: String = "", kind: GroupKind = .local, subscriptionURL: String? = nil) {
        self.name = name
        self.details = details
        self.kind = kind
        self.subscriptionURL = subscriptionURL
    }
}

public enum StoreError: Error, Equatable, CustomStringConvertible, Sendable {
    case locked, notFound, invalid(String)
    public var description: String {
        switch self {
        case .locked: "Rule editing is turned off in Security settings."
        case .notFound: "That item no longer exists."
        case .invalid(let m): m
        }
    }
}

/// Everything the store saves to disk. Dates use ISO 8601.
public struct PersistedState: Codable, Sendable {
    public var configuration: Configuration
    public var ruleMetadata: [String: RuleMetadata]
    public var groupMetadata: [String: GroupMetadata]
    public var activeProfileID: String?
    public var settings: AppSettings
    public init(
        configuration: Configuration, ruleMetadata: [String: RuleMetadata], groupMetadata: [String: GroupMetadata], activeProfileID: String?,
        settings: AppSettings
    ) {
        self.configuration = configuration
        self.ruleMetadata = ruleMetadata
        self.groupMetadata = groupMetadata
        self.activeProfileID = activeProfileID
        self.settings = settings
    }
}

/// Storage seam. A service-backed implementation can replace the local one once the daemon exposes configuration writes.
public protocol ConfigurationPersisting: Sendable {
    func load() throws -> PersistedState?
    func save(_ state: PersistedState) throws
    /// Moves what `load()` could not read out of the way, so that the next `save` does not destroy it. Returns where it went,
    /// or nil when this storage has nothing it can move.
    func setAsideUnreadable(at date: Date) throws -> URL?
}
extension ConfigurationPersisting {
    public func setAsideUnreadable(at date: Date) throws -> URL? { nil }
}

/// Keeps a file that could not be read: renames it next to itself as `<name>.unreadable-<UTC time>`, never over an older copy.
enum UnreadableFile {
    static func setAside(_ url: URL, at date: Date, fileSystem: any FileSystem) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        guard let kept = try fileSystem.moveAside(url, suffix: "unreadable-" + formatter.string(from: date)) else { throw FileSystemError.notFound(url.path) }
        return kept
    }
}
public struct InMemoryPersistence: ConfigurationPersisting {
    public init() {}
    public func load() throws -> PersistedState? { nil }
    public func save(_ state: PersistedState) throws {}
}
/// Plain JSON file. The caller chooses the directory; nothing is written until the first edit.
public struct JSONFilePersistence: ConfigurationPersisting {
    public let url: URL
    private let fileSystem: any FileSystem
    public init(url: URL, fileSystem: any FileSystem = LiveFileSystem()) {
        self.url = url
        self.fileSystem = fileSystem
    }
    public func load() throws -> PersistedState? {
        guard let data = try fileSystem.readIfPresent(url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PersistedState.self, from: data)
    }
    public func save(_ state: PersistedState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fileSystem.createDirectory(url.deletingLastPathComponent(), mode: 0o755)
        try fileSystem.replace(url, with: encoder.encode(state), mode: 0o600, durable: false)
    }
    public func setAsideUnreadable(at date: Date) throws -> URL? {
        guard fileSystem.exists(url) else { return nil }
        return try UnreadableFile.setAside(url, at: date, fileSystem: fileSystem)
    }
}

/// Where rules created from alerts and monitor actions go. `RuleStore` is the local implementation.
@MainActor public protocol RuleAuthoring: AnyObject {
    @discardableResult func add(_ rule: Rule, approved: Bool?) throws -> Rule
    /// A rule the service stored may not be on screen yet. When it appears it starts out unapproved.
    func markUnapprovedWhenSeen(_ ruleID: String)
}

@MainActor @Observable public final class RuleStore: RuleAuthoring {
    public internal(set) var policy: Policy
    public internal(set) var profiles: [Profile]
    public internal(set) var ruleMetadata: [String: RuleMetadata]
    public internal(set) var groupMetadata: [String: GroupMetadata]
    public var activeProfileID: String? {
        didSet {
            guard oldValue != activeProfileID else { return }
            onActiveProfileChange?(activeProfileID)
            guard !applyingRemote else { return }
            if isRemote { requestRemoteActiveProfile(activeProfileID) }
            persist()
        }
    }
    public var lastError: String?
    /// Set by settings (Security > Allow rule editing). Mutations throw while this is true.
    public var editingLocked = false
    public var settings: AppSettings {
        didSet {
            editingLocked = !settings.security.allowRuleEditing
            persist()
        }
    }
    public var markNewRulesUnapproved: Bool { settings.advanced.markNewRulesUnapproved }
    private let persistence: any ConfigurationPersisting
    /// The saved file could not be read and could not be moved aside, so nothing is written over it.
    @ObservationIgnored private var savingBlocked = false
    let clock: any WallClock

    // MARK: service-backed mode
    /// Set while the store mirrors the policy service. Local persistence is then off and edits are sent as operations.
    @ObservationIgnored var backend: (any ConfigurationBackend)?
    @ObservationIgnored var knownRevision: UInt64 = 0
    @ObservationIgnored var knownSettingsRevision: UInt64 = 0
    @ObservationIgnored var pendingOps: [ConfigurationOperation] = []
    @ObservationIgnored var flushing = false {
        didSet { if !flushing { Self.wake(&flushWaiters) } }
    }
    @ObservationIgnored var flushWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var settingsPushTask: Task<Void, Never>?
    @ObservationIgnored var settingsPushInFlight = false {
        didSet { if !settingsPushInFlight { Self.wake(&settingsPushWaiters) } }
    }
    @ObservationIgnored var settingsPushWaiters: [CheckedContinuation<Void, Never>] = []
    private static func wake(_ waiters: inout [CheckedContinuation<Void, Never>]) {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
    /// The service's settings envelope could not be decoded. Local settings are then never pushed over it.
    @ObservationIgnored var settingsEnvelopeUnreadable = false
    @ObservationIgnored var applyingRemote = false
    @ObservationIgnored var localBackup: PersistedState?
    @ObservationIgnored var pollCounter = 0
    /// Mode in force according to the service (the active profile's mode), nil in local mode.
    var remoteEffectiveMode: OperationMode?
    public internal(set) var isRemote = false
    /// The service connection dropped and is being re-established: the service's last snapshot stays on screen, read-only.
    public internal(set) var serviceAway = false
    /// Called after the active profile changed from any source: the menu bar, settings, the service, or a push.
    public var onActiveProfileChange: ((String?) -> Void)?
    /// What the service reports. nil until read, and in local mode.
    public internal(set) var activeProfileState: ActiveProfileState?
    public internal(set) var networkStatus: NetworkStatus?
    public internal(set) var filterVerification: FilterVerificationStatus?
    public internal(set) var trafficStatus: TrafficStoreStatus?
    public internal(set) var subscriptions: [SubscriptionInfo] = []
    public internal(set) var pushActive = false
    /// Signature requirements the service remembers for programs (Settings > Security).
    public internal(set) var codeRequirements: [CodeRequirementRecord] = []
    public internal(set) var logCategories: [LogCategoryInfo] = []
    public internal(set) var lastRecrypt: RecryptResult?
    /// The last batch sent to the service was refused. Cleared by the next accepted batch.
    public internal(set) var lastChangeFailed = false
    /// Set by the host so that a pushed prompt change makes the alert list refresh at once.
    public var onPromptsChanged: (() -> Void)?
    @ObservationIgnored var lastPushSequence: UInt64?
    @ObservationIgnored var profileRequestID = 0
    @ObservationIgnored var profileTask: Task<Void, Never>?
    @ObservationIgnored var unapprovedWhenSeen = Set<String>()
    /// Latest sync problem or notice from the service. Cleared by the next successful exchange.
    public internal(set) var syncMessage: String?
    /// Blocklist group id to the number of entries the service did not send (replies stay below the size limit).
    public internal(set) var partialBlocklists: [String: Int] = [:]

    public init(persistence: any ConfigurationPersisting = InMemoryPersistence(), clock: any WallClock = SystemClock()) {
        self.persistence = persistence
        self.clock = clock
        var state: PersistedState?
        var problem: String?
        do { state = try persistence.load() } catch {
            // A file that exists but cannot be read is not a first run: keep it, and never save over it.
            let notice = Self.unreadableNotice(error, persistence: persistence, at: clock.now())
            problem = notice.message
            savingBlocked = notice.blocksSaving
        }
        if let state {
            policy = state.configuration.policy
            profiles = state.configuration.profiles
            ruleMetadata = state.ruleMetadata
            groupMetadata = state.groupMetadata
            activeProfileID = state.activeProfileID
            settings = state.settings
        } else {
            policy = Policy(rules: [])
            profiles = []
            ruleMetadata = [:]
            groupMetadata = [:]
            activeProfileID = nil
            settings = AppSettings()
        }
        lastError = problem
        editingLocked = !settings.security.allowRuleEditing
    }

    /// What to tell the user when the saved configuration could not be read, and whether saving must stay off.
    private static func unreadableNotice(_ error: any Error, persistence: any ConfigurationPersisting, at date: Date) -> (message: String, blocksSaving: Bool) {
        let reason = error.localizedDescription
        do {
            if let kept = try persistence.setAsideUnreadable(at: date) {
                return (
                    "The saved configuration could not be read (\(reason)). "
                        + "It was kept as \(kept.lastPathComponent), and OpenConnection started with an empty one.", false
                )
            }
        } catch {
            return (
                "The saved configuration could not be read (\(reason)) and could not be moved aside (\(error.localizedDescription)). "
                    + "Changes are not saved, so the file is not overwritten.", true
            )
        }
        return ("The saved configuration could not be read (\(reason)). Changes are not saved, so the file is not overwritten.", true)
    }

    /// Text that marks a rule made by an alert that answered itself.
    nonisolated public static let alertTimeoutMarker = "Created automatically after the alert timed out."
    /// Temporary rules that ran out, kept so they can be made permanent. Not saved across launches.
    public internal(set) var expiredTemporary: [Rule] = []
    public var now: Date { clock.now() }
    public var rules: [Rule] { policy.rules }
    public var groups: [RuleGroup] { policy.groups ?? [] }
    public var mode: OperationMode {
        get { remoteEffectiveMode ?? policy.mode ?? .interactive }
        set {
            policy.mode = newValue
            if isRemote {
                remoteEffectiveMode = newValue
                emit([.setOperationMode(newValue)])
            }
            persist()
        }
    }
    public func rule(_ id: String) -> Rule? { policy.rules.first { $0.id == id } }
    public func metadata(for ruleID: String) -> RuleMetadata { ruleMetadata[ruleID] ?? RuleMetadata(createdAt: .distantPast) }
    public func groupName(_ id: String) -> String { groupMetadata[id]?.name ?? id }
    public var configuration: Configuration { Configuration(policy: policy, profiles: profiles) }
    public var blocklists: [RuleGroup] { groups.filter(\.isBlocklist) }
    public var ruleGroups: [RuleGroup] { groups.filter { !$0.isBlocklist } }
    public func rules(inGroup id: String) -> [Rule] { policy.rules.filter { $0.groupID == id } }

    /// An active rule is enabled, its group (if any) enabled, its profile (if any) active, and the filter on.
    public func isActive(_ rule: Rule) -> Bool {
        guard settings.general.filterEnabled, rule.enabled != false else { return false }
        if let g = rule.groupID, let group = groups.first(where: { $0.id == g }) {
            if !group.enabled { return false }
            if let p = activeProfileID, group.disabledInProfiles?.contains(p) == true { return false }
        }
        if let p = rule.profileID, p != activeProfileID { return false }
        if let lifetime = rule.lifetime, lifetime.kind == .untilDate, let d = lifetime.deadline, d <= now { return false }
        return true
    }

    // MARK: guarded mutation
    func guardEditing() throws {
        if editingLocked { throw StoreError.locked }
        if serviceAway { throw StoreError.invalid(Self.serviceAwayMessage) }
    }
    static var serviceAwayMessage: String { tr("The policy service is not reachable, so rules cannot be changed until it reconnects.") }
    func commit(_ candidate: Policy, profiles newProfiles: [Profile]? = nil) throws {
        do { try Configuration(policy: candidate, profiles: newProfiles ?? profiles).validate() } catch { throw StoreError.invalid(String(describing: error)) }
        policy = candidate
        if let newProfiles { profiles = newProfiles }
        persist()
    }

    @discardableResult public func add(_ rule: Rule, approved explicit: Bool? = nil) throws -> Rule {
        let approved = explicit ?? !markNewRulesUnapproved
        try guardEditing()
        var candidate = policy
        candidate.rules.append(rule)
        try commit(candidate)
        ruleMetadata[rule.id] = RuleMetadata(createdAt: now, approved: approved)
        emit([.upsertRule(rule)])
        persist()
        return rule
    }
    /// Adds several rules in one save: all of them or none. The whole set is checked together, the lock applies once, and a service
    /// receives one batch of operations.
    @discardableResult public func add(_ rules: [Rule], approved explicit: Bool? = nil) throws -> [Rule] {
        let approved = explicit ?? !markNewRulesUnapproved
        try guardEditing()
        guard !rules.isEmpty else { return [] }
        var candidate = policy
        candidate.rules.append(contentsOf: rules)
        try commit(candidate)
        for rule in rules { ruleMetadata[rule.id] = RuleMetadata(createdAt: now, approved: approved) }
        emit(rules.map { .upsertRule($0) })
        persist()
        return rules
    }
    public func update(_ rule: Rule) throws {
        try guardEditing()
        guard let index = policy.rules.firstIndex(where: { $0.id == rule.id }) else { throw StoreError.notFound }
        var candidate = policy
        candidate.rules[index] = rule
        try commit(candidate)
        var meta = metadata(for: rule.id)
        meta.modifiedAt = now
        ruleMetadata[rule.id] = meta
        emit([.upsertRule(rule)])
        persist()
    }
    public func setEnabled(_ enabled: Bool, ruleIDs: [String]) throws {
        try guardEditing()
        var candidate = policy
        for id in ruleIDs { if let i = candidate.rules.firstIndex(where: { $0.id == id }) { candidate.rules[i].enabled = enabled ? nil : false } }
        try commit(candidate)
        for id in ruleIDs {
            var m = metadata(for: id)
            m.modifiedAt = now
            ruleMetadata[id] = m
        }
        emit(ruleIDs.filter { id in policy.rules.contains { $0.id == id } }.map { .setRuleEnabled(id: $0, enabled: enabled) })
        persist()
    }
    public func delete(ruleIDs: [String]) throws {
        try guardEditing()
        let ids = Set(ruleIDs)
        var candidate = policy
        candidate.rules.removeAll { ids.contains($0.id) }
        try commit(candidate)
        for id in ids { ruleMetadata.removeValue(forKey: id) }
        emit(ruleIDs.map { .deleteRule(id: $0) })
        persist()
    }
    public func markUnapprovedWhenSeen(_ ruleID: String) {
        if rule(ruleID) != nil {
            var m = metadata(for: ruleID)
            m.approved = false
            ruleMetadata[ruleID] = m
            persist()
        } else {
            unapprovedWhenSeen.insert(ruleID)
        }
    }
    public func approve(ruleIDs: [String]) {
        for id in ruleIDs {
            var m = metadata(for: id)
            m.approved = true
            ruleMetadata[id] = m
        }
        persist()
    }
    /// Converts a temporary rule to a permanent one.
    public func makePermanent(ruleIDs: [String]) throws {
        try guardEditing()
        var candidate = policy
        for id in ruleIDs { if let i = candidate.rules.firstIndex(where: { $0.id == id }) { candidate.rules[i].lifetime = nil } }
        try commit(candidate)
        for id in ruleIDs {
            var m = metadata(for: id)
            m.modifiedAt = now
            ruleMetadata[id] = m
        }
        emit(ruleIDs.compactMap { id in rule(id).map { .upsertRule($0) } })
        persist()
    }
    /// Brings an expired temporary rule back as a permanent one.
    @discardableResult public func makeExpiredPermanent(_ ruleID: String) throws -> Rule {
        guard var rule = expiredTemporary.first(where: { $0.id == ruleID }) else { throw StoreError.notFound }
        rule.lifetime = nil
        rule.id = UUID().uuidString
        rule.notes = ((rule.notes ?? "") + " Made permanent after it expired.").trimmingCharacters(in: .whitespaces)
        let added = try add(rule, approved: true)
        expiredTemporary.removeAll { $0.id == ruleID }
        return added
    }
    public func dismissExpired(_ ruleID: String) { expiredTemporary.removeAll { $0.id == ruleID } }
    public func recordUse(ruleID: String, at date: Date? = nil) {
        guard policy.rules.contains(where: { $0.id == ruleID }) else { return }
        var m = metadata(for: ruleID)
        m.lastUsedAt = date ?? now
        m.useCount += 1
        ruleMetadata[ruleID] = m
        persist()
    }
    public func removeExpiredRules() throws -> Int {
        let rules = policy.rules.filter { $0.lifetime?.kind == .untilDate && ($0.lifetime?.deadline ?? .distantFuture) <= now }
        let expired = rules.map(\.id)
        if !expired.isEmpty {
            try delete(ruleIDs: expired)
            expiredTemporary = Array((expiredTemporary + rules).suffix(200))
        }
        return expired.count
    }

    // MARK: groups and blocklists
    @discardableResult public func addGroup(
        name: String, details: String = "", kind: GroupKind = .local, isBlocklist: Bool = false, subscriptionURL: String? = nil
    ) throws -> RuleGroup {
        try guardEditing()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid("Enter a name for the group.") }
        guard !groupMetadata.values.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw StoreError.invalid("A group named \(trimmed) already exists.")
        }
        let group = RuleGroup(id: UUID().uuidString, enabled: true, isBlocklist: isBlocklist)
        var candidate = policy
        candidate.groups = (candidate.groups ?? []) + [group]
        try commit(candidate)
        groupMetadata[group.id] = GroupMetadata(name: trimmed, details: details, kind: kind, subscriptionURL: subscriptionURL)
        emit([.upsertGroup(group)])
        persist()
        return group
    }
    public func setGroupEnabled(_ enabled: Bool, groupID: String) throws {
        try guardEditing()
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { throw StoreError.notFound }
        var candidate = policy
        candidate.groups?[i].enabled = enabled
        try commit(candidate)
        emit([.upsertGroup(candidate.groups![i])])
    }
    public func renameGroup(_ id: String, name: String, details: String) throws {
        try guardEditing()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StoreError.invalid("Enter a name for the group.") }
        guard var meta = groupMetadata[id] else { throw StoreError.notFound }
        if groupMetadata.contains(where: { $0.key != id && $0.value.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            throw StoreError.invalid("A group named \(trimmed) already exists.")
        }
        meta.name = trimmed
        meta.details = details
        groupMetadata[id] = meta
        persist()
    }
    public func updateGroupMetadata(_ id: String, _ change: (inout GroupMetadata) -> Void) {
        guard var meta = groupMetadata[id] else { return }
        change(&meta)
        groupMetadata[id] = meta
        persist()
    }
    public func deleteGroup(_ id: String, deleteRules: Bool) throws {
        try guardEditing()
        var candidate = policy
        candidate.groups?.removeAll { $0.id == id }
        let members = candidate.rules.filter { $0.groupID == id }.map(\.id)
        if deleteRules {
            candidate.rules.removeAll { $0.groupID == id }
        } else {
            for i in candidate.rules.indices where candidate.rules[i].groupID == id {
                candidate.rules[i].groupID = nil
                candidate.rules[i].enabled = false
            }
        }
        try commit(candidate)
        groupMetadata.removeValue(forKey: id)
        if deleteRules { for m in members { ruleMetadata.removeValue(forKey: m) } } else { approveNot(members) }
        // Kept rules are rewritten first, because the service refuses to delete a group that rules still reference.
        emit((deleteRules ? [] : members.compactMap { m in rule(m).map { .upsertRule($0) } }) + [.deleteGroup(id: id, deleteRules: deleteRules)])
        persist()
    }
    private func approveNot(_ ids: [String]) {
        for id in ids {
            var m = metadata(for: id)
            m.approved = false
            ruleMetadata[id] = m
        }
    }

    /// Imports a blocklist's domains into a (new or existing) blocklist group. Parsing is `BlocklistParser`; no network.
    @discardableResult public func importBlocklist(_ data: Data, name: String, into existing: String? = nil, subscriptionURL: String? = nil) throws -> (
        group: RuleGroup, imported: Int, rejectedLines: [Int]
    ) {
        try guardEditing()
        let parsed = try BlocklistParser.parse(data)
        if let existing, partialBlocklists[existing] != nil {
            throw StoreError.invalid("The service sent only part of this blocklist, so it cannot be refreshed from here.")
        }
        let group: RuleGroup
        if let existing, let g = groups.first(where: { $0.id == existing && $0.isBlocklist }) {
            group = g
        } else {
            group = try addGroup(name: name, kind: subscriptionURL == nil ? .imported : .subscribed, isBlocklist: true, subscriptionURL: subscriptionURL)
        }
        let incoming = BlocklistParser.rules(from: parsed, groupID: group.id)
        let present = Set(policy.rules.filter { $0.groupID == group.id }.map(\.id))
        var candidate = policy
        // Replace the list's contents so a refresh removes entries the publisher dropped.
        candidate.rules.removeAll { $0.groupID == group.id }
        candidate.rules.append(contentsOf: incoming)
        try commit(candidate)
        let incomingIDs = Set(incoming.map(\.id))
        // Only the difference is sent; the group itself was already sent by addGroup.
        emit(present.subtracting(incomingIDs).sorted().map { .deleteRule(id: $0) } + incoming.filter { !present.contains($0.id) }.map { .upsertRule($0) })
        let unapproved = settings.advanced.markNewBlocklistEntriesUnapproved
        for r in incoming where !present.contains(r.id) { ruleMetadata[r.id] = RuleMetadata(createdAt: now, approved: !unapproved) }
        for id in present.subtracting(incoming.map(\.id)) { ruleMetadata.removeValue(forKey: id) }
        updateGroupMetadata(group.id) {
            $0.lastChecked = now
            $0.lastChanged = now
            $0.lastError = nil
        }
        return (group, incoming.count, parsed.rejectedLineNumbers)
    }
    /// Merges a rule file (our JSON policy format) into a group with a chosen strategy.
    public func importRules(_ rules: [Rule], intoGroup id: String, strategy: RuleImportStrategy) throws {
        try guardEditing()
        let before = Set(policy.rules.map(\.id))
        do { policy = try RuleImporter.merge(rules, into: policy, groupID: id, strategy: strategy) } catch {
            throw StoreError.invalid(String(describing: error))
        }
        for r in policy.rules where !before.contains(r.id) { ruleMetadata[r.id] = RuleMetadata(createdAt: now, approved: !markNewRulesUnapproved) }
        let after = Set(policy.rules.map(\.id))
        emit(before.subtracting(after).sorted().map { .deleteRule(id: $0) } + policy.rules.filter { !before.contains($0.id) }.map { .upsertRule($0) })
        persist()
    }
    public func exportRules(inGroup id: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(rules(inGroup: id))
    }

    // MARK: profiles
    public func addProfile(_ profile: Profile) throws {
        try guardEditing()
        try commit(policy, profiles: profiles + [profile])
        emit([.upsertProfile(profile)])
    }
    public func updateProfile(_ profile: Profile) throws {
        try guardEditing()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { throw StoreError.notFound }
        var next = profiles
        next[i] = profile
        try commit(policy, profiles: next)
        emit([.upsertProfile(profile)])
    }
    public func deleteProfile(_ id: String, deleteRules: Bool) throws {
        try guardEditing()
        var candidate = policy
        let members = candidate.rules.filter { $0.profileID == id }.map(\.id)
        if deleteRules {
            candidate.rules.removeAll { $0.profileID == id }
        } else {
            for i in candidate.rules.indices where candidate.rules[i].profileID == id {
                candidate.rules[i].profileID = nil
                candidate.rules[i].enabled = false
            }
        }
        try commit(candidate, profiles: profiles.filter { $0.id != id })
        if deleteRules { for m in members { ruleMetadata.removeValue(forKey: m) } } else { approveNot(members) }
        emit((deleteRules ? members.map { .deleteRule(id: $0) } : members.compactMap { m in rule(m).map { .upsertRule($0) } }) + [.deleteProfile(id: id)])
        if activeProfileID == id { activeProfileID = nil }
        persist()
    }

    // MARK: whole-policy operations
    public func replace(with policy: Policy, profiles: [Profile] = [], groupNames: [String: String] = [:]) throws {
        try guardEditing()
        try requireCompleteForReplacement()
        try commit(policy, profiles: profiles)
        ruleMetadata = Dictionary(uniqueKeysWithValues: policy.rules.map { ($0.id, RuleMetadata(createdAt: now)) })
        for g in policy.groups ?? [] where groupMetadata[g.id] == nil { groupMetadata[g.id] = GroupMetadata(name: groupNames[g.id] ?? g.id) }
        emit([.replaceConfiguration(configuration)])
        persist()
    }
    public func exportBackup() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot())
    }
    public func importBackup(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try guardEditing()
        try requireCompleteForReplacement()
        let state = try decoder.decode(PersistedState.self, from: data)
        do { try state.configuration.validate() } catch { throw StoreError.invalid(String(describing: error)) }
        policy = state.configuration.policy
        profiles = state.configuration.profiles
        ruleMetadata = state.ruleMetadata
        groupMetadata = state.groupMetadata
        activeProfileID = state.activeProfileID
        settings = state.settings
        editingLocked = !settings.security.allowRuleEditing
        emit([.replaceConfiguration(configuration)])
        persist()
    }
    public func snapshot() -> PersistedState {
        PersistedState(
            configuration: configuration, ruleMetadata: ruleMetadata, groupMetadata: groupMetadata, activeProfileID: activeProfileID, settings: settings)
    }
    public func persist() {
        if isRemote {
            if !applyingRemote { scheduleSettingsPush() }
            return
        }
        guard !savingBlocked else { return }
        do { try persistence.save(snapshot()) } catch { lastError = "Could not save configuration: \(error.localizedDescription)" }
    }
}
