import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
@testable import OpenConnectionKit

/// In-memory stand-in for the service's configuration RPCs. It applies operations the way the service documents them
/// (all-or-nothing, expected revision, validation) so the store's optimistic sync can be tested without XPC.
actor FakeBackend: ConfigurationBackend {
    var configuration: Configuration
    var revision: UInt64 = 1
    var settingsData = Data("{}".utf8)
    var settingsRevision: UInt64 = 0
    var activeProfileID: String?
    var repairs: StorageRepairs?
    private var accessLog: [ProgramAccessEntry]?
    var usage: [RuleUsageEntry] = []
    private(set) var applied: [ConfigurationChange] = []
    /// Like a service from before the lists came in pages: all of them at once are too large.
    private var listsAreTooLarge = false
    private(set) var snapshotCalls: [BlocklistChoice] = []
    // optional features
    var profileState = ActiveProfileState(profileID: nil, source: .startup, persisted: true)
    var refuseProfile: ServiceReplyError?
    var settingsRefusal: ServiceReplyError?
    var network = NetworkStatus()
    var verification: FilterVerificationStatus = try! FakeBackend.decode(["enabled": false, "reportsChecked": 0, "mismatchCount": 0, "recent": []])
    var traffic: TrafficStoreStatus = try! FakeBackend.decode(["state": "ok", "generation": 1, "droppedJobs": 0])
    var subs: [SubscriptionInfo] = []
    var subscribeCalls = 0
    var supportsPush = true
    var handler: (@Sendable (ChangeNotification) -> Void)?
    private(set) var profileSets: [String?] = []
    private(set) var releases = 0
    private(set) var focus = FocusStatus()
    private(set) var focusCalls: [FocusChange] = []
    private var heldPrompts: [Prompt] = []
    private(set) var subscriptionCalls: [String] = []
    var explained: (@Sendable (ExplainRequest) -> ExplainReply)?
    func setPush(_ on: Bool) { supportsPush = on }
    func push(_ note: ChangeNotification) { handler?(note) }
    nonisolated func setChangeHandler(_ h: (@Sendable (ChangeNotification) -> Void)?) { Task { await self.storeHandler(h) } }
    func storeHandler(_ h: (@Sendable (ChangeNotification) -> Void)?) { handler = h }
    func activeProfile() async throws -> ActiveProfileState { profileState }
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState {
        profileSets.append(id)
        if let e = refuseProfile { throw AgentClientError.service(e) }
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .manual, persisted: true)
        revision += 0
        return profileState
    }
    func networkStatus() async throws -> NetworkStatus { network }
    private var verificationCallsToLose = 0
    func loseVerificationCalls(_ count: Int) { verificationCallsToLose = count }
    func filterVerification() async throws -> FilterVerificationStatus {
        if verificationCallsToLose > 0 {
            verificationCallsToLose -= 1
            throw AgentClientError.timedOut
        }
        return verification
    }
    func trafficStatus() async throws -> TrafficStoreStatus { traffic }
    private var losesLists = false
    /// The service does not answer which lists it has.
    func setLosesLists(_ on: Bool) { losesLists = on }
    func subscriptions() async throws -> [SubscriptionInfo] {
        if losesLists { throw AgentClientError.timedOut }
        return subs
    }
    private var refusesLists = false
    func setRefusesLists() { refusesLists = true }
    private var losesListAnswer = false
    /// The next list is added or removed, and the answer never comes.
    func loseNextListAnswer() { losesListAnswer = true }
    private func answerAboutList() throws {
        defer { losesListAnswer = false }
        if losesListAnswer { throw AgentClientError.timedOut }
    }
    func addSubscription(_ d: SubscriptionDescriptor) async throws -> SubscriptionInfo {
        subscriptionCalls.append("add:\(d.url)")
        await onTheWay(.subscribe)
        if refusesLists { throw AgentClientError.service(.invalid("The list was refused")) }
        guard d.url.hasPrefix("https://") else { throw AgentClientError.service(.invalid("List address must use HTTPS")) }
        var gs = configuration.policy.groups ?? []
        if !gs.contains(where: { $0.id == d.groupID }) {
            gs.append(RuleGroup(id: d.groupID, enabled: true, isBlocklist: d.kind == .blocklist))
            configuration.policy.groups = gs
            revision += 1
        }
        let info = SubscriptionInfo(descriptor: d, phase: .neverUpdated)
        subs.append(info)
        try answerAboutList()
        return info
    }
    func removeSubscription(id: String, deleteRules: Bool) async throws -> ConfigurationRevisions {
        subscriptionCalls.append("remove:\(id):\(deleteRules)")
        if let s = subs.first(where: { $0.descriptor.id == id }), deleteRules {
            configuration.policy.rules.removeAll { $0.groupID == s.descriptor.groupID }
            configuration.policy.groups?.removeAll { $0.id == s.descriptor.groupID }
        }
        subs.removeAll { $0.descriptor.id == id }
        revision += 1
        try answerAboutList()
        return try await revisions()
    }
    func setSubscriptionActive(id: String, active: Bool) async throws -> SubscriptionInfo {
        subscriptionCalls.append("active:\(id):\(active)")
        guard let i = subs.firstIndex(where: { $0.descriptor.id == id }) else { throw AgentClientError.service(.invalid("unknown online list")) }
        subs[i].descriptor.active = active
        subs[i].phase = active ? .neverUpdated : .disabled
        return subs[i]
    }
    func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo {
        subscriptionCalls.append("schedule:\(id):\(Int(seconds))")
        guard let i = subs.firstIndex(where: { $0.descriptor.id == id }) else { throw AgentClientError.service(.invalid("unknown online list")) }
        subs[i].descriptor.updateIntervalSeconds = seconds
        return subs[i]
    }
    func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult {
        subscriptionCalls.append("update:\(id):\(force)")
        guard let i = subs.firstIndex(where: { $0.descriptor.id == id }) else { throw AgentClientError.service(.invalid("unknown online list")) }
        var r = Rule(id: "sub-\(UUID().uuidString)", action: .deny, destination: Destination(.domain, "ads.example.net"))
        r.groupID = subs[i].descriptor.groupID
        configuration.policy.rules.append(r)
        revision += 1
        subs[i].phase = .upToDate
        subs[i].ruleCount = 1
        subs[i].lastSuccess = Date(timeIntervalSince1970: 1_800_000_000)
        subs[i].parseCounts = ["cosmeticRulesIgnored": 12, "unsupportedRules": 3]
        return SubscriptionUpdateResult(info: subs[i], outcome: .updated, applied: true, revision: revision)
    }
    func subscribeToChanges() async throws -> ChangeNotification {
        subscribeCalls += 1
        guard supportsPush else { throw AgentClientError.service(.unavailable) }
        if let rule = ruleMadeBeforeSubscription { setRule(rule) }
        ruleMadeBeforeSubscription = nil
        if let data = settingsSavedBeforeSubscription { storeSettings(data) }
        settingsSavedBeforeSubscription = nil
        if let id = profileChosenBeforeSubscription { setActiveProfileFromOutside(id) }
        profileChosenBeforeSubscription = nil
        // Like the service, the reply names the revisions in force.
        let state = ChangeState(revisions: try await revisions(), activeProfileID: activeProfileID, pendingPromptCount: 0)
        return ChangeNotification(sequence: 0, kinds: [], state: state)
    }
    /// Another writer's rule that arrives after the app read the configuration and before it is subscribed, so nothing is pushed for it.
    private var ruleMadeBeforeSubscription: Rule?
    func makeRuleBeforeSubscription(_ rule: Rule) { ruleMadeBeforeSubscription = rule }
    private var settingsSavedBeforeSubscription: Data?
    func saveSettingsBeforeSubscription(_ data: Data) { settingsSavedBeforeSubscription = data }
    private var profileChosenBeforeSubscription: String?
    func chooseProfileBeforeSubscription(_ id: String) { profileChosenBeforeSubscription = id }
    /// Stores settings, for another writer and for the app's own save.
    func storeSettings(_ data: Data) {
        settingsData = data
        settingsRevision += 1
    }
    /// An answer can be held on its way: the service has done its part, the app does not know it until `deliver(_:)`.
    enum HeldReply: Hashable { case apply, snapshot, settingsRead, settingsSave, subscribe }
    private var toHold: Set<HeldReply> = []
    private var held: [HeldReply: CheckedContinuation<Void, Never>] = [:]
    func holdNext(_ reply: HeldReply) { toHold.insert(reply) }
    func isHolding(_ reply: HeldReply) -> Bool { held[reply] != nil }
    func deliver(_ reply: HeldReply) { held.removeValue(forKey: reply)?.resume() }
    private func onTheWay(_ reply: HeldReply) async {
        guard toHold.remove(reply) != nil else { return }
        await withCheckedContinuation { held[reply] = $0 }
    }
    func unsubscribeFromChanges() async throws -> Bool { true }
    // change protection, re-encryption and logging
    var requirements: [CodeRequirementRecord] = []
    var logs: [LogCategoryInfo] = []
    private(set) var recrypts: [(UInt64, String)] = []
    func setRequirements(_ r: [CodeRequirementRecord]) { requirements = r }
    func setLogs(_ l: [LogCategoryInfo]) { logs = l }
    func codeRequirements() async throws -> [CodeRequirementRecord] { requirements }
    func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord] {
        guard requirements.contains(where: { $0.key == key }) else { throw AgentClientError.service(.invalid("unknown requirement")) }
        requirements.removeAll { $0.key == key }
        return requirements
    }
    func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult {
        guard expectedRevision == revision else { throw AgentClientError.service(.revisionConflict(current: revision)) }
        recrypts.append((expectedRevision, newKeyIdentifier))
        revision += 1
        return try Self.decode([
            "keyIdentifier": newKeyIdentifier, "previousKeyIdentifier": "old", "revision": Int(revision), "settingsRevision": Int(settingsRevision),
            "rewritten": ["configuration", "settings"]
        ])
    }
    // the history erase (added 30 October 2026)
    private(set) var erases: [Bool] = []
    var eraseRefusal: String?
    func refuseErase(_ wire: String?) { eraseRefusal = wire }
    func setStatistics(_ state: TrafficStoreState) { traffic.state = state }
    var unreadableSubscriptionStore: String?
    private(set) var rollbackAccepts = 0
    var rollbackRefusal: String?
    func setUnreadableSubscriptionStore(_ name: String?) { unreadableSubscriptionStore = name }
    func setRollbackRefusal(_ refusal: String?) { rollbackRefusal = refusal }
    func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus { SubscriptionStoreStatus(unreadableCopy: unreadableSubscriptionStore) }
    func acceptStatisticsRollback() async throws -> TrafficStoreStatus {
        rollbackAccepts += 1
        if let rollbackRefusal { throw AgentClientError.service(ServiceReplyError(wire: rollbackRefusal)) }
        traffic = try FakeBackend.decode(["state": "ok", "generation": 5, "droppedJobs": 0])
        return traffic
    }
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult {
        erases.append(includeRuleUsage)
        if let eraseRefusal { throw AgentClientError.service(ServiceReplyError(wire: eraseRefusal)) }
        traffic.state = .ok
        return EraseHistoryResult(connections: 4, destinations: 3, ruleUsage: includeRuleUsage ? 2 : 0, generation: UInt64(erases.count))
    }
    /// How often the service was told to take its data with it, and what it answers when it refuses.
    private(set) var removalOrders = 0
    private var removalRefusal: String?
    /// Whether the word stands.
    private(set) var erasesOnRemoval = false
    private var refusesKeepingToo = false
    /// `always`: also when it is told to keep its data, like a service that does not listen to this person at all.
    func refuseRemovalOrder(_ wire: String?, always: Bool = false) {
        removalRefusal = wire
        refusesKeepingToo = always
    }
    func setErasesOnRemoval(_ erases: Bool) async throws -> RemovalNotice {
        if let removalRefusal, erases || refusesKeepingToo { throw AgentClientError.service(ServiceReplyError(wire: removalRefusal)) }
        erasesOnRemoval = erases
        if erases { removalOrders += 1 }
        return RemovalNotice(seconds: erases ? 60 : 0)
    }
    func logCategories() async throws -> [LogCategoryInfo] { logs }
    func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] {
        if name == "*" {
            for i in logs.indices { logs[i].level = level }
        } else if let i = logs.firstIndex(where: { $0.name == name }) {
            logs[i].level = level
        } else {
            throw AgentClientError.service(.invalid("unknown category"))
        }
        return logs
    }
    init(rules: [Rule] = [], groups: [RuleGroup] = [], profiles: [Profile] = []) {
        configuration = Configuration(policy: Policy(rules: rules, groups: groups), profiles: profiles)
    }
    func bump() { revision += 1 }
    /// Rules that belong to an administrator, for an app whose person is none.
    private var undeletable: Set<String> = []
    func refuseDeleting(_ ids: Set<String>) { undeletable = ids }
    /// The next change is made, or not even that, and its answer never comes.
    enum LostAnswer { case changeMade, changeNotMade }
    private var lostAnswer: LostAnswer?
    func loseNextAnswer(_ how: LostAnswer) { lostAnswer = how }
    private var readsToFail = 0
    func failReads(_ count: Int) { readsToFail = count }
    /// Answers from now on as it would have at an earlier revision: a late answer.
    func goBack(to earlier: UInt64, rules: [Rule]) {
        revision = earlier
        configuration.policy.rules = RuleList(rules)
    }
    func setRule(_ r: Rule) {
        configuration.policy.rules.append(r)
        revision += 1
    }
    func setUsage(_ u: [RuleUsageEntry]) { usage = u }
    private var pollsToLose = 0
    func losePolls(_ count: Int) { pollsToLose = count }
    func revisions() async throws -> ConfigurationRevisions {
        if pollsToLose > 0 {
            pollsToLose -= 1
            throw AgentClientError.timedOut
        }
        return ConfigurationRevisions(revision: revision, settingsRevision: settingsRevision, repairs: repairs)
    }
    func setRepairs(_ found: StorageRepairs?) { repairs = found }
    func snapshot(with lists: BlocklistChoice) async throws -> ConfigurationSnapshot {
        snapshotCalls.append(lists)
        if readsToFail > 0 {
            readsToFail -= 1
            await onTheWay(.snapshot)
            throw AgentClientError.timedOut
        }
        if listsAreTooLarge && lists == .all { throw AgentClientError.oversizedReply }
        var c = configuration
        var omitted: [String: Int] = [:]
        for g in c.policy.groups ?? [] where g.isBlocklist {
            let count = c.policy.rules.rules(inGroup: g.id).count
            guard listsAreTooLarge || !lists.takes(count) else { continue }
            omitted[g.id] = count
            c.policy.rules.removeRules(inGroup: g.id)
        }
        let json: [String: Any] = [
            "revision": Int(revision), "settingsRevision": Int(settingsRevision),
            "configuration": try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(c)),
            "effectiveMode": (activeProfileID.flatMap { id in c.profiles.first { $0.id == id }?.mode } ?? c.policy.mode ?? .interactive).rawValue,
            "omittedRuleCounts": omitted
        ].merging(activeProfileID.map { ["activeProfileID": $0] } ?? [:]) { a, _ in a }
        var answer = try WireCoding.decoder.decode(ConfigurationSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        answer.pausedLists = repairs?.pausedLists
        await onTheWay(.snapshot)
        return answer
    }
    private static func make(_ operation: ConfigurationOperation, in c: inout Configuration, active: inout String?) {
        switch operation {
        case .upsertRule(let r): if let i = c.policy.rules.firstIndex(where: { $0.id == r.id }) { c.policy.rules[i] = r } else { c.policy.rules.append(r) }
        case .deleteRule(let id): c.policy.rules.removeAll { $0.id == id }
        case .setRuleEnabled(let id, let enabled):
            if let i = c.policy.rules.firstIndex(where: { $0.id == id }) { c.policy.rules[i].enabled = enabled ? nil : false }
        case .upsertGroup(let g):
            var gs = c.policy.groups ?? []
            if let i = gs.firstIndex(where: { $0.id == g.id }) { gs[i] = g } else { gs.append(g) }
            c.policy.groups = gs
        case .deleteGroup(let id, let deleteRules):
            if deleteRules { c.policy.rules.removeAll { $0.groupID == id } }
            c.policy.groups?.removeAll { $0.id == id }
        case .upsertProfile(let p): if let i = c.profiles.firstIndex(where: { $0.id == p.id }) { c.profiles[i] = p } else { c.profiles.append(p) }
        case .deleteProfile(let id): c.profiles.removeAll { $0.id == id }
        case .setOperationMode(let m): c.policy.mode = m
        case .setActiveProfile(let id): active = id
        case .replaceNameList(let group, let names):
            c.policy.groups = (c.policy.groups ?? []).filter { $0.id != group.id } + [group]
            var entries = BlocklistParser.rules(for: names, groupID: group.id)
            entries.switchOff(c.policy.rules.rules(inGroup: group.id).switchedOffIDs)
            c.policy.rules.removeRules(inGroup: group.id)
            c.policy.rules.append(entries)
        case .replaceConfiguration(let n): c = n
        }
    }
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult {
        let lost = lostAnswer
        lostAnswer = nil
        if lost == .changeNotMade { throw AgentClientError.timedOut }
        guard change.expectedRevision == revision else { throw AgentClientError.service(.revisionConflict(current: revision)) }
        let isRefused = change.operations.contains { if case .deleteRule(let id) = $0 { undeletable.contains(id) } else { false } }
        if isRefused { throw AgentClientError.service(.unauthorized) }
        var (c, active) = (configuration, activeProfileID)
        for operation in change.operations { Self.make(operation, in: &c, active: &active) }
        let removed = change.operations.compactMap { if case .deleteRule(let id) = $0 { id } else { nil } }
        do { _ = try ConfigurationProjection.effectivePolicy(configuration: c, activeProfileID: active) } catch {
            throw AgentClientError.service(.invalid(String(describing: error)))
        }
        configuration = c
        activeProfileID = active
        revision += 1
        applied.append(change)
        if lost != nil { throw AgentClientError.timedOut }
        let reply: ConfigurationChangeResult = try Self.decode(
            [
                "revision": Int(revision),
                "effectiveMode": (active.flatMap { id in c.profiles.first { $0.id == id }?.mode } ?? c.policy.mode ?? .interactive).rawValue,
                "removedRuleIDs": removed
            ].merging(active.map { ["activeProfileID": $0] } ?? [:]) { a, _ in a })
        await onTheWay(.apply)
        return reply
    }
    func settingsSnapshot() async throws -> SettingsSnapshot {
        let answer = try WireCoding.decoder.decode(
            SettingsSnapshot.self, from: JSONSerialization.data(withJSONObject: ["revision": Int(settingsRevision), "data": settingsData.base64EncodedString()])
        )
        await onTheWay(.settingsRead)
        return answer
    }
    func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions {
        if let settingsRefusal { throw AgentClientError.service(settingsRefusal) }
        // Like AgentClient, which does not send a larger object.
        guard change.data.count <= ConfigurationWire.maximumSettingsBytes else { throw AgentClientError.invalidConfiguration }
        // Like AgentClient, a cancelled caller gets CancellationError instead of a reply.
        try Task.checkCancellation()
        guard change.expectedRevision == settingsRevision else { throw AgentClientError.service(.revisionConflict(current: settingsRevision)) }
        storeSettings(change.data)
        let answer = try await revisions()
        await onTheWay(.settingsSave)
        // Also for one that is cancelled while the reply is out.
        try Task.checkCancellation()
        return answer
    }
    func ruleUsage() async throws -> [RuleUsageEntry] { usage }
    static func decode<T: Decodable>(_ json: [String: Any]) throws -> T {
        try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

extension FakeBackend {
    func setRefuse(_ e: ServiceReplyError?) { refuseProfile = e }
    /// An account that is no administrator may look at the settings and not save them.
    func refuseSettings(_ e: ServiceReplyError?) { settingsRefusal = e }
    func setNetwork(_ n: NetworkStatus) { network = n }
    func setVerification(_ v: FilterVerificationStatus) { verification = v }
    func setTraffic(_ t: TrafficStoreStatus) { traffic = t }
    /// The service from before this start of the app: it was told about a Focus and held questions in it.
    func holdFocus(_ status: FocusStatus, questions: [Prompt] = []) {
        focus = status
        heldPrompts = questions
        focus.heldQuestions = questions.count
    }
    /// Like the service: a change that is not newer changes nothing.
    func setFocus(_ choice: FocusChoice, at time: TimeInterval) async throws -> FocusStatus {
        focusCalls.append(FocusChange(choice, at: time))
        if time > focus.changedAt ?? -.infinity { (focus.choice, focus.changedAt) = (choice, time) }
        return focus
    }
    func focusStatus() async throws -> FocusStatus { focus }
    func takeHeldQuestions() async throws -> [Prompt] {
        guard !focus.choice.holdsQuestions else { return [] }
        defer { (heldPrompts, focus.heldQuestions) = ([], 0) }
        return heldPrompts
    }
    func releaseProfileChoice() async throws -> ActiveProfileState {
        releases += 1
        profileState = ActiveProfileState(profileID: nil, source: .startup)
        activeProfileID = nil
        return profileState
    }
    func setFailOversize() { listsAreTooLarge = true }
    func setActiveProfileFromOutside(_ id: String?) {
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .automatic, persisted: true)
    }
    func holdSettings(_ data: Data) { settingsData = data }
    func holdAccessLog(_ entries: [ProgramAccessEntry]) { accessLog = entries }
    func programAccessLog() async throws -> [ProgramAccessEntry] {
        guard let accessLog else { throw AgentClientError.service(.unavailable) }
        return accessLog
    }
}
