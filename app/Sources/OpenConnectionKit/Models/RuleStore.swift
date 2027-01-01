import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Builds the configuration's three parts and joins them: the rules (`repository`), the service link (`mirror`) and the settings
/// (`settingsStore`). Views read the parts themselves. The members left here forward for the older models that still take a `RuleStore`.
@MainActor @Observable public final class RuleStore {
    public let settingsStore: SettingsStore
    public let repository: RuleRepository
    public let mirror: ConfigurationMirror

    public init(persistence: any ConfigurationPersisting = InMemoryPersistence(), clock: any WallClock = SystemClock()) {
        let file = LocalConfigurationFile(persistence: persistence, clock: clock)
        let settingsStore = SettingsStore(file.loaded?.settings ?? AppSettings())
        let repository = RuleRepository(file: file, settings: settingsStore, clock: clock)
        let mirror = ConfigurationMirror(repository: repository, settings: settingsStore, clock: clock)
        repository.link = mirror
        settingsStore.onChange = { [weak repository] in repository?.persist() }
        self.settingsStore = settingsStore
        self.repository = repository
        self.mirror = mirror
    }

    // MARK: settings
    public var settings: AppSettings {
        get { settingsStore.settings }
        set { settingsStore.settings = newValue }
    }
    public var editingLocked: Bool {
        get { settingsStore.editingLocked }
        set { settingsStore.editingLocked = newValue }
    }

    // MARK: reading the rules
    public var profiles: [Profile] { repository.profiles }
    public var activeProfileID: String? {
        get { repository.activeProfileID }
        set { repository.activeProfileID = newValue }
    }
    public var onActiveProfileChange: ((String?) -> Void)? {
        get { repository.onActiveProfileChange }
        set { repository.onActiveProfileChange = newValue }
    }
    public var mode: OperationMode {
        get { repository.mode }
        set { repository.mode = newValue }
    }
    public var expiredTemporary: [Rule] { repository.expiredTemporary }
    public var now: Date { repository.now }
    public var rules: RuleList { repository.rules }
    public var configuration: Configuration { repository.configuration }
    public var blocklists: [RuleGroup] { repository.blocklists }
    public func rule(_ id: String) -> Rule? { repository.rule(id) }
    public func metadata(for ruleID: String) -> RuleMetadata { repository.metadata(for: ruleID) }
    public func groupName(_ id: String) -> String { repository.groupName(id) }
    public func rules(inGroup id: String) -> RuleList { repository.rules(inGroup: id) }
    public func isActive(_ rule: Rule) -> Bool { repository.isActive(rule) }

    // MARK: editing the rules
    @discardableResult public func add(_ rule: Rule, approved explicit: Bool? = nil) throws -> Rule { try repository.add(rule, approved: explicit) }
    @discardableResult public func add(_ rules: [Rule], approved explicit: Bool? = nil) throws -> [Rule] { try repository.add(rules, approved: explicit) }
    public func update(_ rule: Rule) throws { try repository.update(rule) }
    public func delete(ruleIDs: [String]) throws { try repository.delete(ruleIDs: ruleIDs) }
    public func recordUse(ruleID: String, at date: Date? = nil) { repository.recordUse(ruleID: ruleID, at: date) }
    public func removeExpiredRules() throws -> Int { try mirror.cleanUp { try repository.removeExpiredRules() } }

    // MARK: groups and lists
    @discardableResult public func addGroup(
        name: String, details: String = "", kind: GroupKind = .local, isBlocklist: Bool = false, subscriptionURL: String? = nil
    ) throws -> RuleGroup {
        try repository.addGroup(name: name, details: details, kind: kind, isBlocklist: isBlocklist, subscriptionURL: subscriptionURL)
    }
    @discardableResult public func importBlocklist(_ data: Data, name: String, into existing: String? = nil, subscriptionURL: String? = nil) throws -> (
        group: RuleGroup, imported: Int, rejectedLines: [Int]
    ) {
        try repository.importBlocklist(data, name: name, into: existing, subscriptionURL: subscriptionURL)
    }
    @discardableResult public func installMissingBuiltInBlocklists(from directory: URL? = BuiltInBlocklists.bundledDirectory) throws -> Int {
        try repository.installMissingBuiltInBlocklists(from: directory)
    }

    // MARK: profiles and the whole configuration
    public func addProfile(_ profile: Profile) throws { try repository.addProfile(profile) }
    public func updateProfile(_ profile: Profile) throws { try repository.updateProfile(profile) }
    public func replace(with policy: Policy, profiles: [Profile] = [], groupNames: [String: String] = [:]) throws {
        try repository.replace(with: policy, profiles: profiles, groupNames: groupNames)
    }
    public func exportBackup() throws -> Data { try repository.exportBackup() }
    public func restoreBackup(_ result: LSBackupImportResult, applyProtectedSettings: Bool = false) throws {
        try repository.restoreBackup(result, applyProtectedSettings: applyProtectedSettings)
    }
    func carriedSettings(in result: LSBackupImportResult) -> AppSettings? { repository.carriedSettings(in: result) }

    // MARK: the service link
    public var isRemote: Bool { mirror.isRemote }
    public var lastChangeFailed: Bool { mirror.lastChangeFailed }
    public var syncMessage: String? { mirror.syncMessage }
    public internal(set) var partialBlocklists: [String: Int] {
        get { mirror.partialBlocklists }
        set { mirror.partialBlocklists = newValue }
    }
    var knownRevision: UInt64 { mirror.knownRevision }
    public var onPromptsChanged: (() -> Void)? {
        get { mirror.onPromptsChanged }
        set { mirror.onPromptsChanged = newValue }
    }
    public func attach(_ backend: any ConfigurationBackend) async { await mirror.attach(backend) }
    public func suspendRemote() { mirror.suspendRemote() }
    public func detach() { mirror.detach() }
    public func flushRemote() async { await mirror.flushRemote() }
    public func poll() async { await mirror.poll() }
    public func pushSettingsNow() async { await mirror.settingsSync.pushNow() }
}
