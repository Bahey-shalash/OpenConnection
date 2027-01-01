import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Where rules created from alerts and monitor actions go. `RuleRepository` is the local implementation.
@MainActor public protocol RuleAuthoring: AnyObject {
    @discardableResult func add(_ rules: [Rule], approved: Bool?) throws -> [Rule]
    /// A rule the service stored may not be on screen yet. When it appears it starts out unapproved.
    func markUnapprovedWhenSeen(_ ruleID: String)
}

/// The rules, groups, profiles and their metadata the app works on, and every edit of them. It saves to the local file; while a
/// link says the service holds the configuration, edits go out as operations instead. It knows nothing of the service's protocol.
@MainActor @Observable public final class RuleRepository: RuleAuthoring {
    public internal(set) var policy: Policy {
        willSet { if notesBeforeEdit == nil, let link, link.isRemote, !link.isApplyingRemote { notesBeforeEdit = notes } }
        didSet { onPolicyChange() }
    }
    /// Called after every change of the rules, whoever made it.
    @ObservationIgnored var onPolicyChange: () -> Void = {}
    public internal(set) var profiles: [Profile]
    public internal(set) var ruleMetadata: [String: RuleMetadata]
    public internal(set) var groupMetadata: [String: GroupMetadata]
    public var activeProfileID: String? {
        didSet {
            guard oldValue != activeProfileID else { return }
            onActiveProfileChange?(activeProfileID)
            guard link?.isApplyingRemote != true else { return }
            if isRemote { link?.requestActiveProfile(activeProfileID) }
            persist()
        }
    }
    public var lastError: String?
    /// Called after the active profile changed from any source: the menu bar, settings, the service, or a push.
    public var onActiveProfileChange: ((String?) -> Void)?
    /// Called when the whole configuration was replaced, not changed.
    @ObservationIgnored var onReplaced: () -> Void = {}
    /// Temporary rules that ran out, kept so they can be made permanent. Not saved across launches.
    public internal(set) var expiredTemporary: [Rule] = []
    /// How the filter recognised the programs that connected, by path: what a rule about one is compared with. Empty while the service is away.
    public internal(set) var seenPrograms: [String: SeenProgram] = [:]
    /// Rules the service stored that are not here yet. When one appears it starts out unapproved.
    @ObservationIgnored var unapprovedWhenSeen = Set<String>()
    @ObservationIgnored weak var link: (any ConfigurationLink)?
    /// What was written down when the edit that is being made began. Every edit sets the policy first and ends with `emit`.
    @ObservationIgnored private var notesBeforeEdit: Notes?
    private let file: LocalConfigurationFile
    private let settingsStore: SettingsStore
    let clock: any WallClock

    init(file: LocalConfigurationFile, settings: SettingsStore, clock: any WallClock) {
        self.file = file
        settingsStore = settings
        self.clock = clock
        if let state = file.loaded {
            policy = state.configuration.policy
            profiles = state.configuration.profiles
            ruleMetadata = state.ruleMetadata
            groupMetadata = state.groupMetadata
            activeProfileID = state.activeProfileID
        } else {
            policy = Policy(rules: [])
            profiles = []
            ruleMetadata = [:]
            groupMetadata = [:]
            activeProfileID = nil
        }
        lastError = file.problem
    }

    /// Text that marks a rule made by an alert that answered itself.
    nonisolated public static let alertTimeoutMarker = "Created automatically after the alert timed out."
    /// The same in the app's language. Notes are stored with the marker and shown and edited with this.
    nonisolated static var shownTimeoutMarker: String { tr("Created automatically after the alert timed out.") }
    var settings: AppSettings {
        get { settingsStore.settings }
        set { settingsStore.settings = newValue }
    }
    var isRemote: Bool { link?.isRemote ?? false }
    public var markNewRulesUnapproved: Bool { settings.advanced.markNewRulesUnapproved }
    public var now: Date { clock.now() }
    public var rules: RuleList { policy.rules }
    public var groups: [RuleGroup] { policy.groups ?? [] }
    public var mode: OperationMode {
        get { link?.effectiveMode ?? policy.mode ?? .interactive }
        set {
            policy.mode = newValue
            // Nothing is written down with it.
            notesBeforeEdit = nil
            link?.modeChanged(to: newValue)
            persist()
        }
    }
    public func rule(_ id: String) -> Rule? { policy.rules.rule(id) }
    public func metadata(for ruleID: String) -> RuleMetadata { ruleMetadata[ruleID] ?? RuleMetadata(createdAt: .distantPast) }
    /// The group's name. One that came without a name shows no bare UUID.
    public func groupName(_ id: String) -> String {
        let name = groupMetadata[id].map(Self.shownName) ?? id
        return UUID(uuidString: name) == nil ? name : tr("Unnamed List")
    }
    public var configuration: Configuration { Configuration(policy: policy, profiles: profiles) }
    public var blocklists: [RuleGroup] { groups.filter(\.isBlocklist) }
    public var ruleGroups: [RuleGroup] { groups.filter { !$0.isBlocklist } }
    public func rules(inGroup id: String) -> RuleList { policy.rules.rules(inGroup: id) }
    /// The rules that are no entries of a blocklist: the ones a person reads one by one.
    public var ordinaryRules: RuleList { policy.rules.rules(outside: Set(blocklists.map(\.id))) }

    /// Why a rule is not in effect now, from `RuleActivity`, the engine's own predicates. Empty means it is active.
    public func inactiveReasons(of rule: Rule) -> [RuleActivity.InactiveReason] {
        RuleActivity.inactiveReasons(
            of: rule, groups: groups, filterEnabled: settings.general.filterEnabled, activeProfileID: activeProfileID, at: now)
    }
    /// An active rule is enabled, its group (if any) enabled, its profile (if any) active, its date not passed, and the filter on.
    public func isActive(_ rule: Rule) -> Bool { inactiveReasons(of: rule).isEmpty }

    // MARK: guarded mutation
    func guardEditing() throws {
        if settingsStore.editingLocked { throw StoreError.locked }
        try guardService()
    }
    /// What is chosen while the service is away never reaches it, and the next connection puts the old state back.
    func guardService() throws { if link?.serviceAway == true { throw StoreError.invalid(Self.serviceAwayMessage) } }
    static var serviceAwayMessage: String { tr("The background service is not reachable, so rules cannot be changed until it reconnects.") }
    func commit(_ candidate: Policy, profiles newProfiles: [Profile]? = nil) throws {
        var candidate = candidate
        // The filter is switched in the settings only. A switch of its own, as a file can carry, would turn filtering off unseen.
        candidate.filterEnabled = nil
        do { try Configuration(policy: candidate, profiles: newProfiles ?? profiles).validate() } catch { throw StoreError.invalid(errorText(error)) }
        policy = candidate
        if let newProfiles { profiles = newProfiles }
        persist()
    }
    func emit(_ operations: [ConfigurationOperation]) {
        link?.send(operations, since: notesBeforeEdit)
        notesBeforeEdit = nil
    }
    public func snapshot() -> PersistedState {
        PersistedState(
            configuration: configuration, ruleMetadata: ruleMetadata, groupMetadata: groupMetadata, activeProfileID: activeProfileID, settings: settings)
    }
    /// Saves the local file, or tells the link that what the service keeps for the app changed.
    public func persist() {
        if isRemote {
            link?.localStateChanged()
            return
        }
        if let problem = file.save(snapshot()) { lastError = problem }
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
        guard let index = policy.rules.position(ofID: rule.id) else { throw StoreError.notFound }
        var candidate = policy
        let rule = policy.rules.turned(rule)
        candidate.rules[index] = rule
        let second = policy.rules.second(after: rule)
        let dropped = second == nil && policy.rules.isSecond(rule.id + RulePair.suffix) ? rule.id + RulePair.suffix : nil
        if let second, let place = candidate.rules.position(ofID: second.id) { candidate.rules[place] = second }
        if let dropped { candidate.rules.removeRules(withIDs: [dropped]) }
        try commit(candidate)
        for id in [rule.id, second?.id].compactMap({ $0 }) {
            var meta = metadata(for: id)
            meta.modifiedAt = now
            ruleMetadata[id] = meta
        }
        if let dropped { ruleMetadata[dropped] = nil }
        emit([rule, second].compactMap { $0 }.map { .upsertRule($0) } + (dropped.map { [.deleteRule(id: $0)] } ?? []))
        persist()
    }
    public func setEnabled(_ enabled: Bool, ruleIDs: [String]) throws {
        try guardEditing()
        var candidate = policy
        // Only what changes counts as modified and is sent: "Recent Changes" lists rules by that date.
        let changed = policy.rules.rules(withIDs: Set(policy.rules.withPartners(ruleIDs))).filter { ($0.enabled != false) != enabled }.map(\.id)
        candidate.rules.setEnabled(enabled ? nil : false, of: Set(changed))
        try commit(candidate)
        for id in changed {
            var m = metadata(for: id)
            m.modifiedAt = now
            ruleMetadata[id] = m
        }
        emit(changed.map { .setRuleEnabled(id: $0, enabled: enabled) })
        persist()
    }
    public func delete(ruleIDs: [String]) throws {
        try guardEditing()
        let ruleIDs = policy.rules.withPartners(ruleIDs)
        let ids = Set(ruleIDs)
        var candidate = policy
        candidate.rules.removeRules(withIDs: ids)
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
        for id in policy.rules.withPartners(ruleIDs) {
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
        let changed = policy.rules.rules(withIDs: Set(policy.rules.withPartners(ruleIDs))).filter { ($0.lifetime?.kind ?? .forever) != .forever }.map(\.id)
        for id in changed { if let i = candidate.rules.position(ofID: id) { candidate.rules[i].lifetime = nil } }
        try commit(candidate)
        for id in changed {
            var m = metadata(for: id)
            m.modifiedAt = now
            ruleMetadata[id] = m
        }
        emit(changed.compactMap { id in rule(id).map { .upsertRule($0) } })
        persist()
    }
    public func recordUse(ruleID: String, at date: Date? = nil) {
        let ruleID = policy.rules.isSecond(ruleID) ? RulePair.first(of: ruleID) : ruleID
        guard policy.rules.position(ofID: ruleID) != nil else { return }
        var m = metadata(for: ruleID)
        m.lastUsedAt = date ?? now
        m.useCount += 1
        ruleMetadata[ruleID] = m
        persist()
    }
    public func removeExpiredRules() throws -> Int {
        let rules = policy.rules.individual.filter { $0.lifetime?.hasExpired(at: now) == true }
        let expired = rules.map(\.id)
        if !expired.isEmpty {
            try delete(ruleIDs: expired)
            expiredTemporary = Array((expiredTemporary + rules).suffix(200))
        }
        return expired.count
    }
    /// When the next temporary rule ends; nil while none counts down. One that ended already is not among them.
    var nextExpiry: Date? {
        policy.rules.compactMap { rule in
            guard let lifetime = rule.lifetime, lifetime.kind == .untilDate, !lifetime.hasExpired(at: now) else { return nil }
            return lifetime.deadline
        }.min()
    }
    func approveNot(_ ids: [String]) {
        for id in ids {
            var m = metadata(for: id)
            m.approved = false
            ruleMetadata[id] = m
        }
    }
    /// What a snapshot of the service leaves of the local metadata: metadata of rules and groups that went is dropped, new groups get
    /// the service's names, and rules that were waiting to appear become unapproved.
    func reconcileMetadata() {
        // An entry of a list that is not loaded cannot be told from a rule that went, so that waits until the lists are here.
        if link?.holdsPartialBlocklists != true {
            let known = Set(policy.rules.rules(withIDs: Set(ruleMetadata.keys)).map(\.id))
            ruleMetadata = ruleMetadata.filter { known.contains($0.key) }
        }
        let groupIDs = Set(groups.map(\.id))
        groupMetadata = groupMetadata.filter { groupIDs.contains($0.key) }
        let new = groups.filter { groupMetadata[$0.id] == nil }
        let own = new.isEmpty ? nil : ownList(among: groups, notes: groupMetadata)
        for g in new {
            let kind = g.isBlocklist && g.id != own ? GroupKind.subscribed : .local
            groupMetadata[g.id] = GroupMetadata(name: g.name ?? g.id, details: g.descriptionText ?? "", kind: kind)
        }
        for id in unapprovedWhenSeen where rule(id) != nil {
            var m = ruleMetadata[id] ?? RuleMetadata(createdAt: now)
            m.approved = false
            ruleMetadata[id] = m
            unapprovedWhenSeen.remove(id)
        }
    }
    /// Service-counted usage replaces the local counters, so "last used" reflects real decisions.
    public func applyUsage(_ entries: [RuleUsageEntry]) {
        // The service sends every rule's usage every few seconds, mostly as before. Going through all rules, which blocklists make many, and
        // telling every view about each entry is only for what is new.
        var fresh: [String: RuleMetadata] = [:]
        let entries = policy.rules.addedUp(entries)
        for e in entries {
            var m = ruleMetadata[e.ruleID] ?? RuleMetadata(createdAt: .distantPast)
            m.lastUsedAt = e.lastMatch > 0 ? Date(timeIntervalSince1970: TimeInterval(e.lastMatch)) : nil
            m.useCount = Int(min(e.matchCount, UInt64(Int.max)))
            if m != ruleMetadata[e.ruleID] { fresh[e.ruleID] = m }
        }
        // The service names every rule it has a count of. The counts of the others were erased, there or with its statistics.
        let counted = Set(entries.map(\.ruleID))
        for (id, old) in ruleMetadata where (old.useCount > 0 || old.lastUsedAt != nil) && !counted.contains(id) {
            fresh[id] = old
            fresh[id]?.lastUsedAt = nil
            fresh[id]?.useCount = 0
        }
        guard !fresh.isEmpty else { return }
        let known = policy.rules.rules(withIDs: Set(fresh.keys)).map(\.id)
        guard !known.isEmpty else { return }
        var all = ruleMetadata
        for id in known { all[id] = fresh[id] }
        ruleMetadata = all
    }
}

// MARK: rules whose time ran out

extension RuleRepository {
    /// Whether a rule names a group that is gone, of which nobody knows any more whether it was on.
    func hasLostGroup(_ rule: Rule) -> Bool { rule.groupID.map { id in !groups.contains { $0.id == id } } ?? false }
    /// Brings an expired temporary rule back as a permanent one. Its group or its profile may be gone by now. Without one of them it is kept
    /// switched off, as when the profile was deleted: for every profile it would hold for more than it was made for, and out of a group that
    /// was off it would begin to hold.
    @discardableResult public func makeExpiredPermanent(_ ruleID: String) throws -> Rule {
        guard var rule = expiredTemporary.first(where: { $0.id == ruleID }) else { throw StoreError.notFound }
        let ids = RuleList(expiredTemporary).withPartners([ruleID])
        rule.lifetime = nil
        rule.id = UUID().uuidString
        rule.notes = ((rule.notes ?? "") + tr(" Made permanent after it expired.")).trimmingCharacters(in: .whitespaces)
        let (lostGroup, lostProfile) = (hasLostGroup(rule), rule.profileID.map { id in !profiles.contains { $0.id == id } } ?? false)
        if lostGroup { rule.groupID = nil }
        if lostProfile { rule.profileID = nil }
        let isStray = lostGroup || lostProfile
        if isStray { rule.enabled = false }
        var pair = [rule]
        if ids.count > 1, let old = expiredTemporary.first(where: { $0.id == ids[1] }) {
            var second = rule
            (second.id, second.process, second.helper) = (rule.id + RulePair.suffix, old.process, old.helper)
            pair.append(second)
        }
        try add(pair, approved: !isStray)
        expiredTemporary.removeAll { ids.contains($0.id) }
        return rule
    }
    public func dismissExpired(_ ruleID: String) {
        let ids = RuleList(expiredTemporary).withPartners([ruleID])
        expiredTemporary.removeAll { ids.contains($0.id) }
        persist()
    }
}
