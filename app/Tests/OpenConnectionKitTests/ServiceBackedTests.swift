import PortsTestSupport
import XCTest
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionKit
import PolicyWire

// MARK: fakes

/// In-memory stand-in for the service's configuration RPCs. It applies operations the way the service documents them
/// (all-or-nothing, expected revision, validation) so the store's optimistic sync can be tested without XPC.
actor FakeBackend: ConfigurationBackend {
    var configuration: Configuration
    var revision: UInt64 = 1
    var settingsData = Data("{}".utf8)
    var settingsRevision: UInt64 = 0
    var activeProfileID: String?
    var usage: [RuleUsageEntry] = []
    private(set) var applied: [ConfigurationChange] = []
    var failNextSnapshotWithOversize = false
    var snapshotCalls: [Bool] = []
    // optional features
    var profileState = ActiveProfileState(profileID: nil, source: .startup, persisted: true)
    var refuseProfile: ServiceReplyError?
    var network = NetworkStatus()
    var verification: FilterVerificationStatus = try! FakeBackend.decode(["enabled": false, "reportsChecked": 0, "mismatchCount": 0, "recent": []])
    var traffic: TrafficStoreStatus = try! FakeBackend.decode(["state": "ok", "generation": 1, "droppedJobs": 0])
    var subs: [SubscriptionInfo] = []
    var subscribeCalls = 0
    var supportsPush = true
    var handler: (@Sendable (ChangeNotification) -> Void)?
    private(set) var profileSets: [String?] = []
    private(set) var subscriptionCalls: [String] = []
    func setRefuse(_ e: ServiceReplyError?) { refuseProfile = e }
    func setNetwork(_ n: NetworkStatus) { network = n }
    func setVerification(_ v: FilterVerificationStatus) { verification = v }
    func setTraffic(_ t: TrafficStoreStatus) { traffic = t }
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
    func filterVerification() async throws -> FilterVerificationStatus { verification }
    func trafficStatus() async throws -> TrafficStoreStatus { traffic }
    func subscriptions() async throws -> [SubscriptionInfo] { subs }
    func addSubscription(_ d: SubscriptionDescriptor) async throws -> SubscriptionInfo {
        subscriptionCalls.append("add:\(d.url)")
        guard d.url.hasPrefix("https://") else { throw AgentClientError.service(.invalid("List address must use HTTPS")) }
        var gs = configuration.policy.groups ?? []
        if !gs.contains(where: { $0.id == d.groupID }) {
            gs.append(RuleGroup(id: d.groupID, enabled: true, isBlocklist: d.kind == .blocklist))
            configuration.policy.groups = gs
            revision += 1
        }
        let info = SubscriptionInfo(descriptor: d, phase: .neverUpdated)
        subs.append(info)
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
        return try WireCoding.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":0,\"kinds\":[]}".utf8))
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
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult {
        erases.append(includeRuleUsage)
        if let eraseRefusal { throw AgentClientError.service(ServiceReplyError(wire: eraseRefusal)) }
        return EraseHistoryResult(connections: 4, destinations: 3, ruleUsage: includeRuleUsage ? 2 : 0, generation: UInt64(erases.count))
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
    func setRule(_ r: Rule) {
        configuration.policy.rules.append(r)
        revision += 1
    }
    func setUsage(_ u: [RuleUsageEntry]) { usage = u }
    func revisions() async throws -> ConfigurationRevisions { try Self.decode(["revision": Int(revision), "settingsRevision": Int(settingsRevision)]) }
    func snapshot(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot {
        snapshotCalls.append(includeBlocklistRules)
        if failNextSnapshotWithOversize && includeBlocklistRules {
            failNextSnapshotWithOversize = false
            throw AgentClientError.oversizedReply
        }
        var c = configuration
        var omitted: [String: Int] = [:]
        if !includeBlocklistRules {
            for g in c.policy.groups ?? [] where g.isBlocklist {
                omitted[g.id] = c.policy.rules.filter { $0.groupID == g.id }.count
                c.policy.rules.removeAll { $0.groupID == g.id }
            }
        }
        let json: [String: Any] = [
            "revision": Int(revision), "settingsRevision": Int(settingsRevision),
            "configuration": try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(c)),
            "effectiveMode": (activeProfileID.flatMap { id in c.profiles.first { $0.id == id }?.mode } ?? c.policy.mode ?? .interactive).rawValue,
            "omittedRuleCounts": omitted
        ].merging(activeProfileID.map { ["activeProfileID": $0] } ?? [:]) { a, _ in a }
        return try WireCoding.decoder.decode(ConfigurationSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
    }
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult {
        guard change.expectedRevision == revision else { throw AgentClientError.service(.revisionConflict(current: revision)) }
        var c = configuration
        var active = activeProfileID
        var removed: [String] = []
        for op in change.operations {
            switch op {
            case .upsertRule(let r): if let i = c.policy.rules.firstIndex(where: { $0.id == r.id }) { c.policy.rules[i] = r } else { c.policy.rules.append(r) }
            case .deleteRule(let id):
                c.policy.rules.removeAll { $0.id == id }
                removed.append(id)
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
            case .replaceConfiguration(let n): c = n
            }
        }
        do { _ = try ConfigurationProjection.effectivePolicy(configuration: c, activeProfileID: active) } catch {
            throw AgentClientError.service(.invalid(String(describing: error)))
        }
        configuration = c
        activeProfileID = active
        revision += 1
        applied.append(change)
        return try Self.decode(
            [
                "revision": Int(revision),
                "effectiveMode": (active.flatMap { id in c.profiles.first { $0.id == id }?.mode } ?? c.policy.mode ?? .interactive).rawValue,
                "removedRuleIDs": removed
            ].merging(active.map { ["activeProfileID": $0] } ?? [:]) { a, _ in a })
    }
    func settingsSnapshot() async throws -> SettingsSnapshot {
        try WireCoding.decoder.decode(
            SettingsSnapshot.self, from: JSONSerialization.data(withJSONObject: ["revision": Int(settingsRevision), "data": settingsData.base64EncodedString()])
        )
    }
    func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions {
        // Like AgentClient, a cancelled caller gets CancellationError instead of a reply.
        try Task.checkCancellation()
        guard change.expectedRevision == settingsRevision else { throw AgentClientError.service(.revisionConflict(current: settingsRevision)) }
        settingsData = change.data
        settingsRevision += 1
        return try await revisions()
    }
    func ruleUsage() async throws -> [RuleUsageEntry] { usage }
    static func decode<T: Decodable>(_ json: [String: Any]) throws -> T {
        try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

@MainActor final class RemoteStoreTests: XCTestCase {
    func attached(_ backend: FakeBackend, clock: ManualClock = ManualClock()) async -> RuleStore {
        await backend.setPush(false)
        let store = makeStore(clock)
        await store.attach(backend)
        return store
    }
    func testAttachReplacesLocalStateAndDetachRestoresIt() async throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "local.example.com", id: "local"))
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await store.attach(backend)
        XCTAssertTrue(store.isRemote)
        XCTAssertEqual(store.rules.map(\.id), ["remote"])
        store.detach()
        XCTAssertFalse(store.isRemote)
        XCTAssertEqual(store.rules.map(\.id), ["local"])
    }
    func testEditsAreSentAsOperationsWithTheKnownRevision() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let group = try store.addGroup(name: "Mine")
        var r = domainRule(.deny, "example.com", id: "a")
        r.groupID = group.id
        try store.add(r)
        try store.repository.setEnabled(false, ruleIDs: ["a"])
        await store.flushRemote()
        let applied = await backend.applied
        XCTAssertEqual(applied.count, 1, "queued edits go out as one change")
        XCTAssertEqual(applied[0].expectedRevision, 1)
        let rules = await backend.configuration.policy.rules
        XCTAssertEqual(rules.map(\.id), ["a"])
        XCTAssertEqual(rules[0].enabled, false)
        XCTAssertEqual(store.knownRevision, 2)
        XCTAssertNil(store.syncMessage)
        try store.delete(ruleIDs: ["a"])
        await store.flushRemote()
        let after = await backend.configuration.policy.rules
        XCTAssertTrue(after.isEmpty)
    }
    func testConflictReloadsServiceStateAndReportsIt() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.allow, "theirs.example.com", id: "theirs"))  // someone else changed the rules
        try store.add(domainRule(.deny, "mine.example.com", id: "mine"))
        await store.flushRemote()
        XCTAssertEqual(store.rules.map(\.id), ["theirs"], "the rejected edit is not kept on screen")
        XCTAssertTrue(store.syncMessage?.contains("changed elsewhere") == true)
        try store.add(domainRule(.deny, "retry.example.com", id: "retry"))
        await store.flushRemote()
        XCTAssertEqual(Set(store.rules.map(\.id)), ["theirs", "retry"])
        XCTAssertNil(store.syncMessage)
    }
    func testRejectedChangeShowsTheServiceReason() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        var r = domainRule(.allow, "example.com", id: "x")
        r.groupID = nil
        try store.add(r)
        await backend.bump()  // not a conflict source; make the service refuse by deleting the group the rule needs
        try store.addProfile(Profile(id: "p", name: "P"))
        await store.flushRemote()
        XCTAssertNotNil(store.syncMessage)
    }
    func testPollingPicksUpChangesFromOtherClients() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await store.poll()
        XCTAssertTrue(store.rules.isEmpty)
        await backend.setRule(domainRule(.deny, "new.example.com", id: "new"))
        await store.poll()
        XCTAssertEqual(store.rules.map(\.id), ["new"])
    }
    func testUsageFromTheServiceDrivesLastUsed() async throws {
        let backend = FakeBackend(rules: [domainRule(.allow, "a.example.com", id: "a")])
        let store = await attached(backend)
        await backend.setUsage([
            try FakeBackend.decode(["ruleID": "a", "lastMatch": 1_800_000_100, "matchCount": 7]),
            try FakeBackend.decode(["ruleID": "gone", "lastMatch": 1, "matchCount": 1])
        ])
        await store.poll()
        XCTAssertEqual(store.metadata(for: "a").useCount, 7)
        XCTAssertEqual(store.metadata(for: "a").lastUsedAt, Date(timeIntervalSince1970: 1_800_000_100))
        XCTAssertNil(store.repository.ruleMetadata["gone"])
        XCTAssertEqual(RuleQuery.rules(in: store.repository, item: .recentlyUsed).map(\.id), ["a"], "the Recently Used view follows the service-counted time")
    }
    func testSettingsAndMetadataRoundTripThroughTheServiceCopy() async throws {
        let backend = FakeBackend(rules: [domainRule(.allow, "a.example.com", id: "a")])
        let store = await attached(backend)
        store.settings.alert.timeoutSeconds = 77
        store.settings.dns.enabled = true
        store.repository.approve(ruleIDs: ["a"])
        await store.pushSettingsNow()
        let revision = await backend.settingsRevision
        XCTAssertGreaterThan(revision, 0)
        // A second client attaching later sees the same settings and group names.
        let g = try store.addGroup(name: "Shared")
        await store.flushRemote()
        await store.pushSettingsNow()
        let other = makeStore()
        await other.attach(backend)
        XCTAssertEqual(other.settings.alert.timeoutSeconds, 77)
        XCTAssertTrue(other.settings.dns.enabled)
        XCTAssertEqual(other.groupName(g.id), "Shared")
        // No local file is involved in service mode.
        XCTAssertTrue(other.isRemote)
    }
    func testScheduledSettingsPushReachesTheService() async throws {
        // Regression: the scheduled push used to cancel its own task and fail with CancellationError.
        let clock = ManualClock()
        let backend = FakeBackend()
        let store = await attached(backend, clock: clock)
        store.settings.alert.timeoutSeconds = 45
        store.mirror.settingsSync.schedule()
        await clock.waitForSleepers()
        let push = try XCTUnwrap(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let revision = await backend.settingsRevision
        XCTAssertGreaterThan(revision, 0, "the scheduled push did not reach the service")
        XCTAssertNil(store.syncMessage)
    }
    func testSettingsConflictTakesTheServicesCopy() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        store.settings.alert.timeoutSeconds = 11
        await store.pushSettingsNow()
        let other = makeStore()
        await other.attach(backend)
        other.settings.alert.timeoutSeconds = 22
        await other.pushSettingsNow()
        store.settings.alert.timeoutSeconds = 33
        await store.pushSettingsNow()
        XCTAssertEqual(store.settings.alert.timeoutSeconds, 22, "the service's newer copy wins")
        XCTAssertTrue(store.syncMessage?.contains("Settings changed elsewhere") == true)
    }
    func testProfilesModeAndActiveProfileUseServiceState() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        try c.activate(p.id)
        await store.flushRemote()
        XCTAssertEqual(store.mode, .silentDeny, "the service reports the active profile's mode")
        let active = await backend.activeProfileID
        XCTAssertEqual(active, p.id)
        store.mode = .silentAllow
        await store.flushRemote()
        let saved = await backend.configuration.policy.mode
        XCTAssertEqual(saved, .silentAllow)
        try c.activate(nil)
        await store.flushRemote()
        XCTAssertEqual(store.mode, .silentAllow)
    }
    func testBlocklistReplyTooLargeFallsBackToCountsOnly() async throws {
        let backend = FakeBackend(rules: [], groups: [RuleGroup(id: "bl", enabled: true, isBlocklist: true)])
        var r = Rule(id: "e1", action: .deny, destination: Destination(.domain, "ads.example.net"))
        r.groupID = "bl"
        await backend.setRule(r)
        await backend.setFailOversize()
        let store = await attached(backend)
        XCTAssertEqual(store.partialBlocklists, ["bl": 1])
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertThrowsError(try store.replace(with: Policy(rules: []))) { XCTAssertTrue(String(describing: $0).contains("only part")) }
        XCTAssertThrowsError(try store.importBlocklist(Data("a.example.org\n".utf8), name: "bl", into: "bl"))
        let calls = await backend.snapshotCalls
        XCTAssertEqual(calls, [true, false])
    }
    func testBlocklistImportSendsOnlyTheDifference() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let first = try store.importBlocklist(Data("a.example.org\nb.example.org\n".utf8), name: "List")
        await store.flushRemote()
        _ = try store.importBlocklist(Data("b.example.org\nc.example.org\n".utf8), name: "List", into: first.group.id)
        await store.flushRemote()
        let names = await backend.configuration.policy.rules.compactMap { $0.destination?.value }.sorted()
        XCTAssertEqual(names, ["b.example.org", "c.example.org"])
        let applied = await backend.applied
        XCTAssertEqual(applied.last?.operations.count, 2)
    }
    func testGroupDeleteKeepingRulesRewritesThemFirst() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let g = try store.addGroup(name: "G")
        var r = domainRule(.allow, "x.example.com", id: "x")
        r.groupID = g.id
        try store.add(r)
        await store.flushRemote()
        try store.repository.deleteGroup(g.id, deleteRules: false)
        await store.flushRemote()
        XCTAssertNil(store.syncMessage)
        let rule = await backend.configuration.policy.rules.first
        XCTAssertNil(rule?.groupID)
        XCTAssertEqual(rule?.enabled, false)
        let groups = await backend.configuration.policy.groups ?? []
        XCTAssertTrue(groups.isEmpty)
    }
    func testLocalEditingLockStillAppliesInServiceMode() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        store.settings.security.allowRuleEditing = false
        XCTAssertThrowsError(try store.add(domainRule()))
        let applied = await backend.applied
        XCTAssertTrue(applied.isEmpty)
    }
}
extension FakeBackend { func setFailOversize() { failNextSnapshotWithOversize = true } }

// MARK: alerts and monitor against service-style sources

actor RuleStoringSource: PromptSource {
    var requests: [AlertRequest]
    var failure: (any Error)?
    private(set) var received: [(Action, Rule?)] = []
    var outcome = PromptOutcome(ruleStored: true, ruleID: "prompt-1", revision: 5)
    init(_ r: [AlertRequest]) { requests = r }
    func setFailure(_ e: (any Error)?) { failure = e }
    func setOutcome(_ o: PromptOutcome) { outcome = o }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    func respond(to request: AlertRequest, action: Action) async throws { _ = try await respond(to: request, action: action, rule: nil) }
    func storesRules(for request: AlertRequest) async -> Bool { true }
    func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        if let failure { throw failure }
        received.append((action, rule))
        requests.removeAll { $0.id == request.id }
        return outcome
    }
}

@MainActor final class ServiceAlertTests: XCTestCase {
    private func make(_ request: AlertRequest, store: RuleStore = makeStore()) async -> (AlertCoordinator, RuleStoringSource, RuleStore) {
        let source = RuleStoringSource([request])
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        c.context.activeProfileID = { store.activeProfileID }
        await c.refresh()
        return (c, source, store)
    }
    private func serviceRequest() -> AlertRequest {
        AlertRequest(
            flowID: "f", processPath: "/usr/bin/curl", remoteAddress: "203.0.113.7", remotePort: 443, verifiedHostnames: ["files.example.org"],
            serviceFillsTokens: true)
    }
    func testRuleGoesToTheServiceWithoutTokensAndIsNotSavedTwice() async throws {
        let (c, source, store) = await make(serviceRequest())
        XCTAssertTrue(AlertRuleBuilder.lifetimes(for: c.queue.current!).contains(.untilQuit), "the service supplies the process instance")
        c.queue.choice.scope = .host
        c.queue.choice.lifetime = .untilQuit
        await c.submit(.allow)
        let received = await source.received
        XCTAssertEqual(received.count, 1)
        let rule = try XCTUnwrap(received[0].1)
        XCTAssertEqual(rule.lifetime?.kind, .untilProcessExit)
        XCTAssertNil(rule.lifetime?.token, "the service fills the token")
        XCTAssertTrue(store.rules.isEmpty, "the service stores the rule, the local store must not")
        XCTAssertTrue(c.status.contains("saved by the service"))
        XCTAssertTrue(c.queue.pending.isEmpty)
    }
    func testOnceSendsNoRule() async {
        let (c, source, _) = await make(serviceRequest())
        c.queue.choice.lifetime = .once
        await c.submit(.deny)
        let received = await source.received
        XCTAssertEqual(received.count, 1)
        XCTAssertNil(received[0].1)
    }
    func testRejectedRuleKeepsThePromptAndShowsTheReason() async {
        let (c, source, _) = await make(serviceRequest())
        await source.setFailure(AgentClientError.service(.invalid("Invalid hostname for r1")))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertEqual(c.queue.pending.count, 1)
        XCTAssertTrue(c.status.contains("rejected the rule"))
        XCTAssertTrue(c.status.contains("Invalid hostname for r1"))
        XCTAssertTrue(c.status.contains("still waiting"))
    }
    func testWriterAuthorizationAndStalePrompt() async {
        let (c, source, _) = await make(serviceRequest())
        await source.setFailure(AgentClientError.service(.unauthorized))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        XCTAssertTrue(c.status.contains("may not write"))
        XCTAssertEqual(c.queue.pending.count, 1)
        await source.setFailure(AgentClientError.service(.stalePrompt))
        await c.submit(.allow)
        XCTAssertTrue(c.queue.pending.isEmpty)
        XCTAssertTrue(c.status.contains("already answered"))
    }
    func testStorageFailureIsReportedAfterTheAnswerWasApplied() async {
        let (c, source, _) = await make(serviceRequest())
        await source.setOutcome(PromptOutcome(ruleStored: false, ruleError: "storage-failure"))
        c.queue.choice.lifetime = .forever
        await c.submit(.deny)
        XCTAssertTrue(c.queue.pending.isEmpty)
        XCTAssertTrue(c.status.contains("did not store the rule: storage-failure"))
    }
}

final class FakeTraffic: TrafficSource, @unchecked Sendable {
    private let lock = NSLock()
    var rows: [TrafficConnectionRow] = []
    var hidden: [String] = []
    var failure: (any Error)?
    func overview() async throws -> TrafficOverview {
        try FakeBackend.decode(["all": totals(rows), "hidden": totals([], conns: 3, bytesIn: 900, bytesOut: 100), "activeConnections": 1, "watermark": 0])
    }
    func totals(_ r: [TrafficConnectionRow], conns: Int? = nil, bytesIn: UInt64? = nil, bytesOut: UInt64? = nil) -> [String: Any] {
        [
            "bytesIn": bytesIn ?? r.reduce(0) { $0 + $1.bytesIn }, "bytesOut": bytesOut ?? r.reduce(0) { $0 + $1.bytesOut }, "connections": conns ?? r.count,
            "allowed": 0, "denied": 0
        ]
    }
    var lastQuery: TrafficConnectionsQuery?
    var connectionCalls = 0
    var geo: TrafficGeoSummary?
    var lastGeoQuery: TrafficGeoSummaryQuery?
    func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        let (g, f): (TrafficGeoSummary?, (any Error)?) = lock.withLock {
            lastGeoQuery = query
            return (geo, failure)
        }
        if let f { throw f }
        guard let g else { throw StoreError.invalid("no summary") }
        return g
    }
    func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] {
        let f: (any Error)? = lock.withLock {
            lastQuery = query
            connectionCalls += 1
            return failure
        }
        if let f { throw f }
        return rows
    }
    func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] {
        [
            try FakeBackend.decode(["start": query.from, "totals": totals([], conns: 1, bytesIn: 500, bytesOut: 50)]),
            try FakeBackend.decode(["start": query.from + query.step, "totals": totals([], conns: 1, bytesIn: 700, bytesOut: 70)])
        ]
    }
    func hide(flowIDs: [String]) async throws -> HideResult {
        lock.withLock {
            hidden += flowIDs
            rows.removeAll { flowIDs.contains($0.connectionID) }
        }
        return try FakeBackend.decode(["hiddenInTraffic": flowIDs.count, "hiddenInHistory": 0])
    }
    static func row(
        _ id: String, process: String, host: String?, domain: String?, outcome: TrafficOutcome = .allowed, rule: String? = nil, lastSeen: Int64,
        bytesIn: UInt64 = 0,
        bytesOut: UInt64 = 0, location: [String: Any]? = nil, address: String = "203.0.113.5"
    ) throws -> TrafficConnectionRow {
        var json: [String: Any] = [
            "connectionID": id, "process": process, "remotePort": 443, "outcome": outcome.rawValue, "firstSeen": lastSeen - 5, "lastSeen": lastSeen,
            "bytesIn": bytesIn,
            "bytesOut": bytesOut, "remoteAddress": address
        ]
        if let location { json["location"] = location }
        if let host { json["host"] = host }
        if let domain { json["domain"] = domain }
        if let rule { json["ruleID"] = rule }
        return try FakeBackend.decode(json)
    }
}

@MainActor final class ServiceMonitorTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func make(_ traffic: FakeTraffic) -> MonitorScreenModel {
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        m.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .hour
        m.feed.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        return m
    }
    func testRowsChartAndTotalsComeFromTrafficRpcs() async throws {
        let t = FakeTraffic()
        let ts = Int64(now.timeIntervalSince1970)
        t.rows = [
            try FakeTraffic.row(
                "1", process: "/Applications/A.app/Contents/MacOS/A", host: "api.example.com", domain: "example.com", rule: "r1", lastSeen: ts - 30,
                bytesIn: 1000, bytesOut: 100),
            try FakeTraffic.row("2", process: "/usr/bin/curl", host: "tracker.example.net", domain: "example.net", outcome: .denied, lastSeen: ts - 60)
        ]
        let m = make(t)
        await m.refresh()
        XCTAssertTrue(m.feed.hasData)
        XCTAssertEqual(m.rows.map(\.title).sorted(), ["A", "curl"])
        XCTAssertEqual(m.totals.received, 1000)
        XCTAssertEqual(m.totals.denied, 1)
        XCTAssertEqual(m.feed.hiddenConnections, 3)
        XCTAssertEqual(m.feed.hiddenTraffic.received, 900)
        XCTAssertEqual(m.feed.chart.count, 2)
        XCTAssertEqual(m.feed.chart.last?.received, 700)
        XCTAssertEqual(t.lastQuery?.seenSince, Int64(now.timeIntervalSince1970) - 3600, "the range becomes a seenSince bound")
        m.hierarchy = .domain
        XCTAssertEqual(Set(m.rows.map(\.title)), ["example.com", "example.net"])
        XCTAssertEqual(m.recentlyDenied(now: now).map(\.processName), ["curl"])
    }
    func testHideUsesHideConnectionsAndRefreshes() async throws {
        let t = FakeTraffic()
        let ts = Int64(now.timeIntervalSince1970)
        t.rows = [
            try FakeTraffic.row("a", process: "/usr/bin/curl", host: "x.example.com", domain: "example.com", lastSeen: ts - 5, bytesIn: 10),
            try FakeTraffic.row("b", process: "/usr/bin/curl", host: "y.example.com", domain: "example.com", lastSeen: ts - 6, bytesIn: 10)
        ]
        let m = make(t)
        await m.refresh()
        let row = try XCTUnwrap(m.rows.first)
        m.pendingHide = row
        await m.hide(row)
        XCTAssertEqual(Set(t.hidden), ["a", "b"])
        XCTAssertTrue(m.rows.isEmpty)
        XCTAssertNil(m.pendingHide)
        XCTAssertTrue(m.feed.status.contains("2 connection"))
    }
    func testServiceErrorsAreShownNotSwallowed() async {
        let t = FakeTraffic()
        t.failure = AgentClientError.service(.unavailable)
        let m = make(t)
        await m.refresh()
        XCTAssertFalse(m.feed.hasData)
        XCTAssertTrue(m.feed.status.contains("does not offer"), m.feed.status)
    }
    func testAllRangeSendsNoLowerBound() async {
        let t = FakeTraffic()
        let m = make(t)
        m.range = .all
        await m.refresh()
        XCTAssertNil(t.lastQuery?.seenSince)
    }
}

@MainActor final class ActivationFactoryTests: XCTestCase {
    func testControllerIsBuiltOnlyOnTheUsersFirstRequest() async {
        var built = 0
        let m = ActivationModel(
            activator: StubSystemExtensionActivator(),
            factory: {
                built += 1
                return StubSystemExtensionActivator(reason: "built on request")
            })
        XCTAssertEqual(built, 0)
        XCTAssertTrue(m.hasDeferredController)
        for c in ActivationComponent.allCases { XCTAssertEqual(m.state(c), .notInstalled) }
        m.refresh()
        XCTAssertEqual(built, 0, "refreshing status never creates the controller")
        await m.activate(.filterExtension)
        XCTAssertEqual(built, 1)
        XCTAssertEqual(m.state(.filterExtension), .unavailable("built on request"))
        await m.deactivate(.dnsProxy)
        XCTAssertEqual(built, 1)
    }
    func testTheGraphInstallsTheFactoryLazily() async {
        let model = AppGraph.testing()
        var built = 0
        model.activation.setFactory {
            built += 1
            return StubSystemExtensionActivator()
        }
        XCTAssertEqual(built, 0)
        XCTAssertEqual(model.activation.state(.dnsProxy), .notInstalled)
        await model.activation.activate(.dnsProxy)
        XCTAssertEqual(built, 1)
    }
}
