import XCTest
import Clocks
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import AgentClient
@testable import OpenConnectionKit
import PolicyWire

private struct FixedKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 9, count: 32)) }
}

/// The real policy service over a real code-pinned anonymous XPC listener, with the app's own store, alert and monitor models on top.
/// Needs host IPC access like the AgentClient transport tests. Synthetic flow, the test process's own audit token, no daemon.
@MainActor final class RealServiceTests: XCTestCase {
    static let flow1 = UUID().uuidString
    static let flow2 = UUID().uuidString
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
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        // The system temporary folder: SwiftPM runs tests in a sandbox that refuses reads under a fixed /private/tmp path.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("app-real-service-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: FixedKeys())
        _ = try await store.save(Configuration(policy: Policy(rules: [])), keyIdentifier: "k1", expectedRevision: nil)
        let storedConfig = try await store.load()
        let loaded = try XCTUnwrap(storedConfig)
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
            let summary = await configuration.summary()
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
        try? FileManager.default.removeItem(at: h.directory)
    }

    func testStoreAlertAndMonitorAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        // 1. The store mirrors the service and writes through updateConfiguration with revisions.
        // A real service pushes in real time, so the store runs on the live clock too (its revision check is a 0.3 s timer).
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        XCTAssertTrue(store.isRemote, store.syncMessage ?? "")
        let group = try store.addGroup(name: "Real group")
        try store.add(domainRule(.deny, "blocked.example.com", id: "blocked-1"))
        await store.flushRemote()
        XCTAssertNil(store.syncMessage)
        let snap = try await h.client.configuration(includeBlocklistRules: true)
        XCTAssertEqual(snap.configuration.policy.rules.map(\.id), ["blocked-1"])
        XCTAssertEqual(snap.configuration.policy.groups?.map(\.id), [group.id])
        XCTAssertEqual(snap.revision, store.knownRevision)
        // 2. A second writer makes our revision stale: the next edit is refused, reported, and the list is reloaded.
        _ = try await h.client.updateConfiguration(
            ConfigurationChange(expectedRevision: snap.revision, operations: [.upsertRule(domainRule(.allow, "other.example.com", id: "other-1"))]))
        try store.add(domainRule(.deny, "late.example.com", id: "late-1"))
        await store.flushRemote()
        XCTAssertTrue(store.syncMessage?.contains("changed elsewhere") == true, store.syncMessage ?? "nil")
        XCTAssertEqual(Set(store.rules.map(\.id)), ["blocked-1", "other-1"])
        // 3. Settings round trip through the service's encrypted copy.
        store.settings.alert.timeoutSeconds = 61
        store.repository.approve(ruleIDs: ["blocked-1"])
        await store.pushSettingsNow()
        let copy = try await h.client.settings()
        XCTAssertGreaterThan(copy.revision, 0)
        let fresh = makeStore(SystemClock())
        await fresh.attach(h.client)
        XCTAssertEqual(fresh.settings.alert.timeoutSeconds, 61)
        XCTAssertEqual(fresh.groupName(group.id), "Real group")

        // 4. A prompt answered with a rule: the service stores it and fills the lifetime token.
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else { return XCTFail("expected a prompt") }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.authoring = store.repository
        alerts.context.settings = { store.settings.alert }
        await alerts.refresh()
        let request = try XCTUnwrap(alerts.queue.current)
        XCTAssertTrue(request.serviceFillsTokens)
        XCTAssertEqual(request.remoteAddress, "192.0.2.77")
        alerts.queue.choice.scope = .host
        alerts.queue.choice.lifetime = .untilQuit
        await alerts.submit(.allow)
        XCTAssertTrue(alerts.status.contains("saved by the service"), alerts.status)
        let stored = try await h.client.configuration(includeBlocklistRules: true).configuration.policy.rules.first {
            $0.notes?.contains("connection alert") == true
        }
        let rule = try XCTUnwrap(stored)
        XCTAssertEqual(rule.action, .allow)
        XCTAssertEqual(rule.lifetime?.kind, .untilProcessExit)
        XCTAssertNotNil(rule.lifetime?.token, "the service filled the process-instance token")
        XCTAssertEqual(rule.destination?.value, "192.0.2.77")
        // The service pushes a hint when it stores the rule; the poll is only a safety net.
        for _ in 0..<80 where store.rule(rule.id) == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        let revs = try await h.client.configurationRevisions()
        XCTAssertNotNil(
            store.rule(rule.id),
            "known=\(store.knownRevision) service=\(revs.revision) ids=\(store.rules.map(\.id)) the pushed hint (or a later poll) "
                + "shows the rule the service stored; push=\(store.mirror.pushActive) seq=\(String(describing: store.mirror.lastPushSequence)) "
                + "pending=\(store.mirror.pendingOps.count) flushing=\(store.mirror.flushing.busy) msg=\(store.syncMessage ?? "-")"
        )
        // 5. Once stores nothing.
        let flow2 = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: Self.flow2, sourceAppAuditToken: AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .tcp,
                remoteAddress: "192.0.2.78", remotePort: 9443, assertedHostname: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        guard case .pending = try await h.coordinator.evaluate(flow2.flow, principal: flow2.principal) else { return XCTFail("expected a second prompt") }
        await alerts.refresh()
        alerts.queue.choice.lifetime = .once
        await alerts.submit(.deny)
        let after = try await h.client.configuration(includeBlocklistRules: true)
        XCTAssertEqual(after.configuration.policy.rules.filter { $0.notes?.contains("connection alert") == true }.count, 1, "once is answered, not stored")

        // 6. Monitor: statistics and hide through the traffic RPCs.
        let monitor = MonitorScreenModel()
        monitor.feed.trafficSource = h.client
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        monitor.feed.readPreferences = { prefs }
        monitor.writePreferences = { prefs = $0 }
        await monitor.refresh()
        XCTAssertTrue(monitor.feed.hasData, monitor.feed.status)
        let ids = monitor.feed.connections.map(\.id)
        XCTAssertTrue(ids.contains(Self.flow1) && ids.contains(Self.flow2), "\(ids)")
        XCTAssertEqual(monitor.feed.connections.first { $0.id == Self.flow2 }?.outcome, .denied)
        let row = try XCTUnwrap(monitor.rows.first)
        await monitor.hide(row)
        XCTAssertTrue(monitor.feed.connections.isEmpty, monitor.feed.status)
        XCTAssertGreaterThan(monitor.feed.hiddenConnections, 0)
        // A client-side check mirrors the service: only canonical UUID flow IDs may be hidden.
        do {
            _ = try await h.client.hideConnections(flowIDs: ["not-a-uuid"])
            XCTFail("accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
        await store.poll()
    }

    func testServiceRefusesInvalidRuleAndPromptStaysPending() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else { return XCTFail("expected a prompt") }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.settings = { AppSettings.Alert() }
        await alerts.refresh()
        let request = try XCTUnwrap(alerts.queue.current)
        // A rule whose action disagrees with the answer is refused by the service.
        var bad = Rule(id: "bad", action: .deny)
        bad.destination = Destination(.domain, "example.com")
        do {
            _ = try await h.client.respondWithRule(token: request.id, forFlowID: request.flowID, action: .allow, rule: bad)
            XCTFail("accepted")
        } catch { guard case AgentClientError.service(.invalid) = error else { return XCTFail("\(error)") } }
        await alerts.refresh()
        XCTAssertEqual(alerts.queue.pending.count, 1, "the prompt is still waiting")
        XCTAssertTrue(AlertAnswering.describe(AgentClientError.service(.invalid("x")), serviceStores: true).contains("still waiting"))
    }

    func testProfilePushStatusAndCancelAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let store = makeStore(SystemClock())
        await store.attach(h.client)
        XCTAssertTrue(store.isRemote, store.syncMessage ?? "")
        XCTAssertTrue(store.mirror.pushActive, "subscribeToChanges succeeded over XPC")
        // Status endpoints.
        XCTAssertEqual(store.mirror.status.trafficStatus?.state, .ok)
        XCTAssertNotNil(store.mirror.status.filterVerification)
        XCTAssertNotNil(store.mirror.status.activeProfileState)
        // A profile is chosen through setActiveProfile and persisted by the service.
        let profiles = ProfileController(store: store)
        let p = try profiles.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        try profiles.activate(p.id)
        await store.flushRemote()
        let state = try await h.client.activeProfile()
        XCTAssertEqual(state.profileID, p.id)
        XCTAssertEqual(state.source, .manual)
        XCTAssertEqual(store.mode, .silentDeny, "the service applies the profile's mode")
        // A second client's change arrives as a push, not by polling.
        let other = try AgentClient(listenerEndpoint: h.server.listener.endpoint, peerPin: h.pin, timeoutSeconds: 10)
        defer { other.disconnect() }
        let pushed = expectation(description: "pushed hint reached the store")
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
        await fulfillment(of: [pushed], timeout: 6)
        watcher.cancel()
        XCTAssertNil(store.activeProfileID)
        // Cancel: the test process is alive, so the service refuses.
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else { return XCTFail("expected a prompt") }
        let alerts = AlertCoordinator()
        alerts.context.source = h.client
        alerts.context.settings = { AppSettings.Alert() }
        await alerts.refresh()
        let request = try XCTUnwrap(alerts.queue.current)
        XCTAssertNotEqual(request.processEnded, true, "a running process is not reported as ended")
        await alerts.cancel(all: false)
        XCTAssertEqual(alerts.queue.pending.count, 1, "the prompt of a running process stays")
        XCTAssertTrue(alerts.status.contains("still running") || alerts.status.contains("did not cancel"), alerts.status)
        // Subscriptions need a host-provided manager. This harness has none, so the service says so plainly.
        do {
            _ = try await h.client.subscriptions()
            XCTFail("no manager")
        } catch { XCTAssertEqual(error as? AgentClientError, .service(.unavailable)) }
        // Network status is empty until discovery reports.
        let net = try await h.client.networkStatus()
        XCTAssertNil(net.snapshot)
    }
}
