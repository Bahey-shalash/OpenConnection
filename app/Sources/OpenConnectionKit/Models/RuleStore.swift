import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Builds the configuration's three parts and joins them: the rules (`repository`), the service link (`mirror`) and the settings
/// (`settingsStore`). Its other members only forward. They are the surface views and the older models still use; those move to the
/// parts as views stop reaching through `AppModel`.
@MainActor @Observable public final class RuleStore: RuleAuthoring {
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
    nonisolated public static var alertTimeoutMarker: String { RuleRepository.alertTimeoutMarker }
    public static var myBlocklistName: String { RuleRepository.myBlocklistName }
    static var serviceAwayMessage: String { RuleRepository.serviceAwayMessage }
    public var policy: Policy { repository.policy }
    public var profiles: [Profile] { repository.profiles }
    public var ruleMetadata: [String: RuleMetadata] { repository.ruleMetadata }
    public var groupMetadata: [String: GroupMetadata] { repository.groupMetadata }
    public var activeProfileID: String? {
        get { repository.activeProfileID }
        set { repository.activeProfileID = newValue }
    }
    public var lastError: String? {
        get { repository.lastError }
        set { repository.lastError = newValue }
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
    public var markNewRulesUnapproved: Bool { repository.markNewRulesUnapproved }
    public var now: Date { repository.now }
    public var rules: [Rule] { repository.rules }
    public var groups: [RuleGroup] { repository.groups }
    public var configuration: Configuration { repository.configuration }
    public var blocklists: [RuleGroup] { repository.blocklists }
    public var ruleGroups: [RuleGroup] { repository.ruleGroups }
    public func rule(_ id: String) -> Rule? { repository.rule(id) }
    public func metadata(for ruleID: String) -> RuleMetadata { repository.metadata(for: ruleID) }
    public func groupName(_ id: String) -> String { repository.groupName(id) }
    public func rules(inGroup id: String) -> [Rule] { repository.rules(inGroup: id) }
    public func inactiveReasons(of rule: Rule) -> [RuleActivity.InactiveReason] { repository.inactiveReasons(of: rule) }
    public func isActive(_ rule: Rule) -> Bool { repository.isActive(rule) }
    public func builtInGroup(_ id: String) -> RuleGroup? { repository.builtInGroup(id) }
    public func group(_ groupID: String, appliesIn profileID: String?) -> Bool { repository.group(groupID, appliesIn: profileID) }
    public func status(of record: DestinationRecord, inProfile profileID: String? = nil) -> DestinationStatus {
        repository.status(of: record, inProfile: profileID)
    }
    public func statuses(of records: [DestinationRecord], inProfile profileID: String? = nil) -> [String: DestinationStatus] {
        repository.statuses(of: records, inProfile: profileID)
    }
    public func snapshot() -> PersistedState { repository.snapshot() }
    public func persist() { repository.persist() }

    // MARK: editing the rules
    @discardableResult public func add(_ rule: Rule, approved explicit: Bool? = nil) throws -> Rule { try repository.add(rule, approved: explicit) }
    @discardableResult public func add(_ rules: [Rule], approved explicit: Bool? = nil) throws -> [Rule] { try repository.add(rules, approved: explicit) }
    public func update(_ rule: Rule) throws { try repository.update(rule) }
    public func setEnabled(_ enabled: Bool, ruleIDs: [String]) throws { try repository.setEnabled(enabled, ruleIDs: ruleIDs) }
    public func delete(ruleIDs: [String]) throws { try repository.delete(ruleIDs: ruleIDs) }
    public func markUnapprovedWhenSeen(_ ruleID: String) { repository.markUnapprovedWhenSeen(ruleID) }
    public func approve(ruleIDs: [String]) { repository.approve(ruleIDs: ruleIDs) }
    public func makePermanent(ruleIDs: [String]) throws { try repository.makePermanent(ruleIDs: ruleIDs) }
    @discardableResult public func makeExpiredPermanent(_ ruleID: String) throws -> Rule { try repository.makeExpiredPermanent(ruleID) }
    public func dismissExpired(_ ruleID: String) { repository.dismissExpired(ruleID) }
    public func recordUse(ruleID: String, at date: Date? = nil) { repository.recordUse(ruleID: ruleID, at: date) }
    public func removeExpiredRules() throws -> Int { try repository.removeExpiredRules() }

    // MARK: groups and lists
    @discardableResult public func addGroup(
        name: String, details: String = "", kind: GroupKind = .local, isBlocklist: Bool = false, subscriptionURL: String? = nil
    ) throws -> RuleGroup {
        try repository.addGroup(name: name, details: details, kind: kind, isBlocklist: isBlocklist, subscriptionURL: subscriptionURL)
    }
    public func setGroupEnabled(_ enabled: Bool, groupID: String) throws { try repository.setGroupEnabled(enabled, groupID: groupID) }
    public func renameGroup(_ id: String, name: String, details: String) throws { try repository.renameGroup(id, name: name, details: details) }
    public func updateGroupMetadata(_ id: String, _ change: (inout GroupMetadata) -> Void) { repository.updateGroupMetadata(id, change) }
    public func deleteGroup(_ id: String, deleteRules: Bool) throws { try repository.deleteGroup(id, deleteRules: deleteRules) }
    public func setGroup(_ groupID: String, disabled: Bool, inProfile profileID: String) throws {
        try repository.setGroup(groupID, disabled: disabled, inProfile: profileID)
    }
    @discardableResult public func importBlocklist(_ data: Data, name: String, into existing: String? = nil, subscriptionURL: String? = nil) throws -> (
        group: RuleGroup, imported: Int, rejectedLines: [Int]
    ) {
        try repository.importBlocklist(data, name: name, into: existing, subscriptionURL: subscriptionURL)
    }
    public func importRules(_ rules: [Rule], intoGroup id: String, strategy: RuleImportStrategy) throws {
        try repository.importRules(rules, intoGroup: id, strategy: strategy)
    }
    public func exportRules(inGroup id: String) throws -> Data { try repository.exportRules(inGroup: id) }
    @discardableResult public func installBuiltIn(_ item: BuiltInBlocklist, from directory: URL? = BuiltInBlocklists.bundledDirectory) throws -> RuleGroup {
        try repository.installBuiltIn(item, from: directory)
    }
    @discardableResult public func installMissingBuiltInBlocklists(from directory: URL? = BuiltInBlocklists.bundledDirectory) throws -> Int {
        try repository.installMissingBuiltInBlocklists(from: directory)
    }
    @discardableResult public func myBlocklist() throws -> RuleGroup { try repository.myBlocklist() }
    @discardableResult public func blockEverywhere(destination server: String) throws -> Rule { try repository.blockEverywhere(destination: server) }
    @discardableResult public func blockForProgram(_ record: DestinationRecord) throws -> Rule { try repository.blockForProgram(record) }
    @discardableResult public func allow(_ record: DestinationRecord, inProfile profileID: String?) throws -> Rule {
        try repository.allow(record, inProfile: profileID)
    }

    // MARK: profiles and the whole configuration
    public func addProfile(_ profile: Profile) throws { try repository.addProfile(profile) }
    public func updateProfile(_ profile: Profile) throws { try repository.updateProfile(profile) }
    public func deleteProfile(_ id: String, deleteRules: Bool) throws { try repository.deleteProfile(id, deleteRules: deleteRules) }
    public func replace(with policy: Policy, profiles: [Profile] = [], groupNames: [String: String] = [:]) throws {
        try repository.replace(with: policy, profiles: profiles, groupNames: groupNames)
    }
    public func exportBackup() throws -> Data { try repository.exportBackup() }
    public func importBackup(_ data: Data) throws { try repository.importBackup(data) }
    public func restoreBackup(_ result: LSBackupImportResult, applyProtectedSettings: Bool = false) throws {
        try repository.restoreBackup(result, applyProtectedSettings: applyProtectedSettings)
    }
    func carriedSettings(in result: LSBackupImportResult) -> AppSettings? { repository.carriedSettings(in: result) }

    // MARK: the service link
    public var isRemote: Bool { mirror.isRemote }
    public var serviceAway: Bool { mirror.serviceAway }
    public var pushActive: Bool { mirror.pushActive }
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
    public var activeProfileState: ActiveProfileState? { mirror.status.activeProfileState }
    public var networkStatus: NetworkStatus? { mirror.status.networkStatus }
    public var filterVerification: FilterVerificationStatus? { mirror.status.filterVerification }
    public var trafficStatus: TrafficStoreStatus? { mirror.status.trafficStatus }
    public var subscriptions: [SubscriptionInfo] { mirror.status.subscriptions }
    public var codeRequirements: [CodeRequirementRecord] { mirror.status.codeRequirements }
    public var logCategories: [LogCategoryInfo] { mirror.status.logCategories }
    public var lastRecrypt: RecryptResult? { mirror.status.lastRecrypt }
    public func attach(_ backend: any ConfigurationBackend) async { await mirror.attach(backend) }
    public func suspendRemote() { mirror.suspendRemote() }
    public func detach() { mirror.detach() }
    public func flushRemote() async { await mirror.flushRemote() }
    public func poll() async { await mirror.poll() }
    public func handleChange(_ note: ChangeNotification) async { await mirror.handleChange(note) }
    public func applyUsage(_ entries: [RuleUsageEntry]) { repository.applyUsage(entries) }
    public func pushSettingsNow() async { await mirror.settingsSync.pushNow() }
    public func refreshStatus() async { await mirror.refreshStatus() }
    public func refreshSubscriptions() async { await mirror.refreshSubscriptions() }
    public func refreshCodeRequirements() async { await mirror.refreshCodeRequirements() }
    public func removeCodeRequirement(key: String) async { await mirror.removeCodeRequirement(key: key) }
    public func refreshLogCategories() async { await mirror.refreshLogCategories() }
    public func setLogCategory(_ name: String, level: LogLevel) async { await mirror.setLogCategory(name, level: level) }
    @discardableResult public func recryptConfiguration(newKeyIdentifier: String) async -> RecryptResult? {
        await mirror.recryptConfiguration(newKeyIdentifier: newKeyIdentifier)
    }
    @discardableResult public func eraseHistory(includeRuleUsage: Bool = false) async -> EraseHistoryResult? {
        await mirror.eraseHistory(includeRuleUsage: includeRuleUsage)
    }
    @discardableResult public func addSubscription(
        url: String, name: String, kind: SubscriptionKindWire, interval: SubscriptionInterval = .manual, disableNewAllowRules: Bool = true
    ) async throws -> SubscriptionInfo {
        try await mirror.addSubscription(url: url, name: name, kind: kind, interval: interval, disableNewAllowRules: disableNewAllowRules)
    }
    public func subscription(forGroup id: String) -> SubscriptionInfo? { mirror.subscription(forGroup: id) }
    public func removeSubscription(_ info: SubscriptionInfo, deleteRules: Bool) async throws {
        try await mirror.removeSubscription(info, deleteRules: deleteRules)
    }
    public func setSubscriptionActive(_ info: SubscriptionInfo, active: Bool) async throws { try await mirror.setSubscriptionActive(info, active: active) }
    public func setSubscriptionSchedule(_ info: SubscriptionInfo, _ interval: SubscriptionInterval) async throws {
        try await mirror.setSubscriptionSchedule(info, interval)
    }
    @discardableResult public func updateSubscription(_ info: SubscriptionInfo, force: Bool) async throws -> SubscriptionUpdateResult {
        try await mirror.updateSubscription(info, force: force)
    }
}
