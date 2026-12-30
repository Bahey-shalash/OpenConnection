import AgentClient
import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyService
import PolicyServiceTestSupport
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

private struct FixedKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 9, count: 32)) }
}

/// The real policy service over a real code-pinned anonymous XPC listener, with the app's own store, alert and monitor models on top.
/// Needs host IPC access like the AgentClient transport tests. Synthetic flow, the test process's own audit token, no daemon.
///
/// Real XPC, the live clock and the test process's own code identity: an integration suite. The waits that remain are real-time waits for a
/// push from the service (TST-ARCH-02: the only tests allowed to wait on real time are the integration suites of live adapters).
@Suite(.tags(.integration))
@MainActor struct RealServiceIntegrationTests {
    static let flow1 = UUID().uuidString
    static let flow2 = UUID().uuidString
    let scratch = ScratchFolder("app-real-service")

    struct Harness {
        let client: AgentClient
        let server: AuthenticatedAgentListener
        let coordinator: PolicyCoordinator
        let changes: ServiceChangeHub
        let configuration: ConfigurationService
        let directory: URL
        let flow: Flow
        let principal: AgentPrincipal
        let pin: PeerCodePin
    }
    func makeHarness() async throws -> Harness {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        // The system temporary folder: SwiftPM runs tests in a sandbox that refuses reads under a fixed /private/tmp path.
        let directory = try scratch.directory()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: FixedKeys())
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "k1", expectedRevision: nil)
        let storedConfig = try await store.load()
        let loaded = try #require(storedConfig)
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        let changes = ServiceChangeHub()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []), observer: hub, changes: changes)
        let settings = EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: FixedKeys(), keyIdentifier: "k1")
        let state = EncryptedSettingsStore(
            url: directory.appendingPathComponent("state.enc"), keys: FixedKeys(), keyIdentifier: "k1", format: EncryptedSettingsStore.stateFormat)
        let configuration = try await ConfigurationService(
            store: store, settingsStore: settings, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: coordinator, traffic: hub,
            stateStore: state, changes: changes)
        changes.setStateProvider { principal in
            let summary = await configuration.summary(for: principal.userID)
            return ChangeState(
                revisions: summary.revisions, activeProfileID: summary.activeProfileID,
                pendingPromptCount: await coordinator.pendingPromptCount(for: principal), filterMismatchCount: configuration.filterVerifier.mismatchCount)
        }
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, configuration: configuration, traffic: hub,
            writers: .listed([geteuid()]), changes: changes)
        server.activate()
        let resolved = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: Self.flow1, sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.77", remotePort: 8443,
                assertedHostname: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin, timeoutSeconds: 10)
        return Harness(
            client: client, server: server, coordinator: coordinator, changes: changes, configuration: configuration, directory: directory, flow: resolved.flow,
            principal: resolved.principal, pin: pin)
    }
    func teardown(_ h: Harness) {
        h.client.disconnect()
        h.server.invalidate()
    }

    @Test("the service explains a block by a list and the exception made in the app")
    func serviceExplainsAListAndItsException() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        try store.repository.importBlocklist(Data("ads.example.com\n".utf8), name: "Ads")
        await store.flushRemote()
        let c = MonitorConnection(id: "c", processPath: "/usr/bin/true", host: "ads.example.com", remoteAddress: "192.0.2.1", firstSeen: Date())
        let blocked = try await store.mirror.reason(for: c)
        #expect(blocked.title == "Blocked by the list “Ads”.")
        #expect(blocked.details.first == "Entry in the list: ads.example.com")
        try store.repository.allowSite("ads.example.com")
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        let allowed = try await store.mirror.reason(for: c)
        #expect(allowed.access != .block)
        #expect(allowed.details.contains("The list “Ads” leaves out ads.example.com because you allowed it."))
    }

    @Test("a long list is imported, saved, restored and read back against the real service")
    func aLongListGoesThereAndBack() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        try store.add(domainRule(id: "own"))
        let names = (0..<25_000).map { "tracker-\($0).advertising.example" }
        let list = try store.importBlocklist(Data(names.joined(separator: "\n").utf8), name: "Long").group.id
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        let expected = store.repository.policy.rules
        #expect(await h.configuration.currentPolicy().rules == expected)

        let backup = try store.exportBackup()
        try store.repository.deleteGroup(list, deleteRules: true)
        try store.repository.importBackup(backup)
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        #expect(await h.configuration.currentPolicy().rules == expected, "a backup with a long list is one request")

        let other = makeStore(SystemClock())
        other.mirror.showsLists = { false }
        await other.attach(h.client)
        #expect(other.partialBlocklists == [list: 25_000] && other.rules.map(\.id) == ["own"])
        other.mirror.showsLists = { true }
        await other.mirror.loadLists()
        #expect(other.repository.policy.rules == expected, "every entry, in the order of the service")
    }

    @Test("the store, the alert and the monitor work against the real service")
    func storeAlertAndMonitorWorkAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        // 1. The store mirrors the service and writes through updateConfiguration with revisions.
        // A real service pushes in real time, so the store runs on the live clock too (its revision check is a 0.3 s timer).
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        #expect(store.isRemote, "\(store.syncMessage ?? "")")
        let group = try store.addGroup(name: "Real group")
        try store.add(domainRule(.deny, "blocked.example.com", id: "blocked-1"))
        await store.flushRemote()
        #expect(store.syncMessage == nil)
        let snap = try await h.client.configuration(includeBlocklistRules: true)
        #expect(snap.configuration.policy.rules.map(\.id) == ["blocked-1"])
        #expect(snap.configuration.policy.groups?.map(\.id) == [group.id])
        #expect(snap.revision == store.knownRevision)
        // 2. A second writer makes our revision stale: the next edit is refused, reported, and the list is reloaded.
        _ = try await h.client.updateConfiguration(
            ConfigurationChange(expectedRevision: snap.revision, operations: [.upsertRule(domainRule(.allow, "other.example.com", id: "other-1"))]))
        try store.add(domainRule(.deny, "late.example.com", id: "late-1"))
        await store.flushRemote()
        #expect(store.syncMessage?.contains("changed elsewhere") == true, "\(store.syncMessage ?? "nil")")
        #expect(Set(store.rules.map(\.id)) == ["blocked-1", "other-1"])
        // 3. Settings round trip through the service's encrypted copy.
        store.settings.alert.timeoutSeconds = 61
        store.repository.approve(ruleIDs: ["blocked-1"])
        await store.pushSettingsNow()
        let copy = try await h.client.settings()
        #expect(copy.revision > 0)
        // A second app has its own connection. A connection holds one subscription and one handler, so sharing `h.client`
        // would take the pushes away from `store`.
        let second = try AgentClient(listenerEndpoint: h.server.listener.endpoint, peerPin: h.pin, timeoutSeconds: 10)
        defer { second.disconnect() }
        let fresh = makeStore(SystemClock())
        await fresh.attach(second)
        #expect(fresh.settings.alert.timeoutSeconds == 61)
        #expect(fresh.groupName(group.id) == "Real group")

        // 4. A prompt answered with a rule: the service stores it and fills the lifetime token.
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else {
            Issue.record("expected a prompt")
            return
        }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        let request = try #require(alerts.queue.current)
        #expect(request.serviceFillsTokens)
        #expect(request.remoteAddress == "192.0.2.77")
        alerts.queue.choice.scope = .host
        alerts.queue.choice.lifetime = .untilQuit
        let hintsBefore = store.mirror.lastPushSequence
        await alerts.submit(.allow)
        #expect(alerts.status.contains("saved by the service"), "\(alerts.status)")
        let stored = try await h.client.configuration(includeBlocklistRules: true).configuration.policy.rules.first {
            $0.notes?.contains("from a question") == true
        }
        let rule = try #require(stored)
        #expect(rule.action == .allow)
        #expect(rule.lifetime?.kind == .untilProcessExit)
        #expect(rule.lifetime?.token != nil, "the service filled the process-instance token")
        #expect(rule.destination?.value == "192.0.2.77")
        // The service pushes a hint when it stores the rule. Nothing polls here, so only that can bring it, however long a busy machine takes.
        await until("the pushed hint shows the rule") { store.rule(rule.id) != nil && store.mirror.lastPushSequence != hintsBefore }
        let revs = try await h.client.configurationRevisions()
        #expect(
            store.rule(rule.id) != nil,
            """
            known=\(store.knownRevision) service=\(revs.revision) ids=\(store.rules.map(\.id)) the pushed hint \
            shows the rule the service stored; push=\(store.mirror.pushActive) seq=\(String(describing: store.mirror.lastPushSequence)) \
            pending=\(store.mirror.pendingOps.count) flushing=\(store.mirror.flushing.busy) msg=\(store.syncMessage ?? "-")
            """
        )
        // 5. Once stores nothing.
        let flow2 = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: Self.flow2, sourceAppAuditToken: AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .tcp,
                remoteAddress: "192.0.2.78", remotePort: 9443, assertedHostname: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        guard case .pending = try await h.coordinator.evaluate(flow2.flow, principal: flow2.principal) else {
            Issue.record("expected a second prompt")
            return
        }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .once
        await alerts.submit(.deny)
        let after = try await h.client.configuration(includeBlocklistRules: true)
        #expect(after.configuration.policy.rules.filter { $0.notes?.contains("from a question") == true }.count == 1, "once is answered, not stored")

        // 6. Monitor: statistics and hide through the traffic RPCs.
        let monitor = MonitorScreenModel()
        monitor.feed.trafficSource = h.client
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        monitor.feed.readPreferences = { prefs }
        monitor.writePreferences = { prefs = $0 }
        await monitor.refresh()
        #expect(monitor.feed.hasData, "\(monitor.feed.status)")
        let ids = monitor.feed.connections.map(\.id)
        #expect(ids.contains(Self.flow1) && ids.contains(Self.flow2), "\(ids)")
        #expect(monitor.feed.connections.first { $0.id == Self.flow2 }?.outcome == .denied)
        let row = try #require(monitor.rows.first)
        await monitor.hide(row)
        #expect(monitor.feed.connections.isEmpty, "\(monitor.feed.status)")
        #expect(monitor.feed.hiddenConnections > 0)
        // A client-side check mirrors the service: only canonical UUID flow IDs may be hidden.
        await #expect(throws: AgentClientError.invalidConfiguration, "accepted") { _ = try await h.client.hideConnections(flowIDs: ["not-a-uuid"]) }
        await store.poll()
    }

    @Test("an answer counts when the connection the alert showed has closed and an equal one waits")
    func anAnswerOutlivesTheConnectionShown() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let owner = UUID()
        var retry = h.flow
        retry.id = UUID().uuidString
        for flow in [h.flow, retry] { _ = try await h.coordinator.evaluateProvider(flow, principal: h.principal, owner: owner) }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.settings = { AppSettings.Alert() }
        await alerts.refresh()
        #expect(alerts.queue.pending.map(\.flowID) == [h.flow.id])
        #expect(await h.coordinator.retireProvider(flowID: h.flow.id, owner: owner))
        await alerts.submit(.allow)
        #expect(alerts.queue.pending.isEmpty, "\(alerts.status)")
        #expect(await h.coordinator.decision(for: retry.id)?.action == .allow)
    }

    @Test("the service refuses an invalid rule and the prompt stays pending")
    func serviceRefusesAnInvalidRuleAndThePromptStaysPending() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else {
            Issue.record("expected a prompt")
            return
        }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.settings = { AppSettings.Alert() }
        await alerts.refresh()
        let request = try #require(alerts.queue.current)
        // A rule whose action disagrees with the answer is refused by the service.
        var bad = Rule(id: "bad", action: .deny)
        bad.destination = Destination(.domain, "example.com")
        let error = await #expect(throws: AgentClientError.self, "accepted") {
            _ = try await h.client.respondWithRule(token: request.id, action: .allow, rule: bad)
        }
        guard case .service(.invalid)? = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        await alerts.refresh()
        #expect(alerts.queue.pending.count == 1, "the prompt is still waiting")
        #expect(AlertAnswering.describe(AgentClientError.service(.invalid("x")), serviceStores: true).contains("still waiting"))
    }

    @Test("a profile, the push, the status and the cancel work against the real service")
    func profilePushStatusAndCancelWorkAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        #expect(store.isRemote, "\(store.syncMessage ?? "")")
        #expect(store.mirror.pushActive, "subscribeToChanges succeeded over XPC")
        // Status endpoints.
        #expect(store.mirror.status.trafficStatus?.state == .ok)
        #expect(store.mirror.status.filterVerification != nil)
        #expect(store.mirror.status.activeProfileState != nil)
        // A profile is chosen through setActiveProfile and persisted by the service.
        let profiles = ProfileController(store: store)
        let p = try profiles.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        try profiles.activate(p.id)
        await store.flushRemote()
        let state = try await h.client.activeProfile()
        #expect(state.profileID == p.id)
        #expect(state.source == .manual)
        #expect(store.mode == .silentDeny, "the service applies the profile's mode")
        // A second client's change arrives as a push, not by polling.
        let other = try AgentClient(listenerEndpoint: h.server.listener.endpoint, peerPin: h.pin, timeoutSeconds: 10)
        defer { other.disconnect() }
        let pushed = Occurrence()
        let watcher = Task { @MainActor in
            for _ in 0..<100 {
                if store.activeProfileID == nil {
                    pushed.fulfill()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        _ = try await other.setActiveProfile(nil)
        await pushed.wait(timeout: .seconds(6), "pushed hint reached the store")
        watcher.cancel()
        #expect(store.activeProfileID == nil)
        // Cancel: the test process is alive, so the service refuses.
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else {
            Issue.record("expected a prompt")
            return
        }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.settings = { AppSettings.Alert() }
        await alerts.refresh()
        let request = try #require(alerts.queue.current)
        #expect(request.processEnded != true, "a running process is not reported as ended")
        await alerts.cancel(all: false)
        #expect(alerts.queue.pending.count == 1, "the prompt of a running process stays")
        #expect(alerts.status.contains("still running") || alerts.status.contains("did not cancel"), "\(alerts.status)")
        // Subscriptions need a host-provided manager. This harness has none, so the service says so plainly.
        await #expect(throws: AgentClientError.service(.unavailable), "no manager") { _ = try await h.client.subscriptions() }
        // Network status is empty until discovery reports.
        let net = try await h.client.networkStatus()
        #expect(net.snapshot == nil)
    }
}
