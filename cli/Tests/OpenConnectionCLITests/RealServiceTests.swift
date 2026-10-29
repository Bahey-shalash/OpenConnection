import XCTest
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import ConnectionHistory
import AgentClient
@testable import OpenConnectionCLI
import PolicyWire

private struct FixedKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 9, count: 32)) }
}

/// The CLI against the real policy service over a real code-pinned anonymous XPC listener, through the real `AgentClient`.
/// Like the app's and the service's transport tests it needs host IPC access: synthetic flow, this test process's own audit token, no daemon.
final class RealServiceTests: XCTestCase {
    struct Harness {
        let service: ClientService
        let server: AuthenticatedAgentListener
        let coordinator: PolicyCoordinator
        let directory: URL
        let flow: Flow
        let principal: AgentPrincipal
    }
    func makeHarness(dnsTelemetry: DNSTelemetryHub? = nil) async throws -> Harness {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let directory = URL(fileURLWithPath: "/private/tmp/cli-real-service-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        TestDirectoryCleanup.track(directory)
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: FixedKeys())
        _ = try await store.save(sampleConfiguration(), keyIdentifier: "k1", expectedRevision: nil)
        let stored = try await store.load()
        let loaded = try XCTUnwrap(stored)
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        let coordinator = try PolicyCoordinator(policy: loaded.configuration.policy, observer: hub)
        let settings = EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: FixedKeys(), keyIdentifier: "k1")
        let configuration = try await ConfigurationService(
            store: store, settingsStore: settings, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: coordinator, traffic: hub)
        let history = try ConnectionHistoryStore()
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history, configuration: configuration, traffic: hub,
            writers: .listed([geteuid()]), dnsTelemetry: dnsTelemetry)
        server.activate()
        let resolved = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: UUID().uuidString, sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.77", remotePort: 8443,
                assertedHostname: nil, timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin, timeoutSeconds: 10)
        return Harness(
            service: ClientService(client: client), server: server, coordinator: coordinator, directory: directory, flow: resolved.flow,
            principal: resolved.principal)
    }
    func teardown(_ h: Harness) {
        h.service.client.disconnect()
        h.server.invalidate()
        try? FileManager.default.removeItem(at: h.directory)
    }

    func testCommandsAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let files = MemoryFiles()
        func go(_ args: [String]) async -> Run { await invoke(args, service: h.service, files: files, now: Date()) }

        // Settings round trip through the encrypted settings store.
        var r = await go(["write-preference", "settings.alert.timeoutSeconds", "42"])
        XCTAssertEqual(r.status, 0, r.err)
        r = await go(["read-preference", "settings.alert.timeoutSeconds"])
        XCTAssertEqual(r.out, "42\n", r.err)
        r = await go(["list-preferences"])
        XCTAssertTrue(r.out.contains("settings.alert.timeoutSeconds = 42"), r.out)

        // Rule groups: the change goes through updateConfiguration and shows in the next listing.
        r = await go(["rulegroup", "-e", "Apple Apps"])
        XCTAssertEqual(r.status, 0, r.err)
        r = await go(["rulegroup"])
        XCTAssertTrue(r.out.contains("enabled  group      apple"), r.out)

        // Profiles: runtime activation is reported back by the service.
        r = await go(["profile", "-a", "cafe"])
        XCTAssertEqual(r.status, 0, r.err)
        r = await go(["profile"])
        XCTAssertTrue(r.out.contains("*  cafe"), r.out)
        r = await go(["profile", "-d"])
        XCTAssertEqual(r.status, 0, r.err)

        // Export, change, restore: the backup brings the old state back, with revision checks on both sides.
        r = await go(["export-model", "/backup.json"])
        XCTAssertEqual(r.status, 0, r.err)
        r = await go(["rulegroup", "-d", "apple", "-d", "blk"])
        XCTAssertEqual(r.status, 0, r.err)
        r = await go(["restore-model", "--expect-revision", "0", "/backup.json"])
        XCTAssertEqual(r.status, 1, "wrong expected revision is refused")
        r = await go(["restore-model", "/backup.json"])
        XCTAssertEqual(r.status, 0, r.err + r.out)
        r = await go(["rulegroup"])
        XCTAssertTrue(r.out.contains("enabled  group      apple"), r.out)
        let backup = try WireCoding.decoder.decode(ModelFile.self, from: XCTUnwrap(files["/backup.json"]))
        XCTAssertEqual(backup.configuration.policy.rules.count, 3)
        r = await go(["restore-model", "-l", "/backup.json"])
        XCTAssertTrue(r.out.contains("user 501"), r.out)

        // Traffic and history: one prompted flow shows up as a pending decision in statistics and an entry only once it is decided.
        guard case .pending = try await h.coordinator.evaluate(h.flow, principal: h.principal) else { return XCTFail("expected a prompt") }
        r = await go(["log-traffic"])
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(r.out.contains("Totals:"), r.out)
        r = await go(["log-traffic", "-b", "2020-01-01", "-j"])
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(try JSONSerialization.jsonObject(with: Data(r.out.utf8)) is [Any])
        r = await go(["log", "-l", "1h", "-j"])
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertTrue(try JSONSerialization.jsonObject(with: Data(r.out.utf8)) is [Any])

        // Restrictions and the host-dependent commands.
        r = await go(["restrictions", "-j"])
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(r.out.utf8)).userID, h.principal.userID)
        r = await go(["update-rule-groups"])
        XCTAssertEqual(r.status, 1)
        XCTAssertTrue(r.err.contains("does not provide"), "no subscription scheduler in this harness: " + r.err)
        r = await go(["capture-traffic", "/bin/ls"])
        XCTAssertEqual(r.status, 3)

        // A stale write: a second writer moves the revision between this tool's read and write.
        let revisions = try await h.service.revisions()
        _ = try await h.service.updateConfiguration(ConfigurationChange(expectedRevision: revisions.revision, operations: [.setOperationMode(.silentDeny)]))
        do {
            _ = try await h.service.updateConfiguration(
                ConfigurationChange(expectedRevision: revisions.revision, operations: [.setOperationMode(.interactive)]))
            XCTFail("stale revision accepted")
        } catch { XCTAssertTrue(Format.describe(error).contains("changed meanwhile"), Format.describe(error)) }
    }

    /// Pins invariants.md K11 and X47: `dns-log`, `dns-log -m` and the geo summary reach the real service through `ClientService` and
    /// `AgentClient` (BUG-CLI-01, fixed in wave 0). None of them answers "not supported" when the service has the calls.
    func testDNSAndGeoCallsReachTheRealServiceThroughClientService() async throws {
        let h = try await makeHarness(dnsTelemetry: DNSTelemetryHub())
        defer { teardown(h) }
        let metrics = await invoke(["dns-log", "-m"], service: h.service)
        XCTAssertEqual(metrics.status, 0, metrics.err)
        XCTAssertFalse(metrics.err.contains("not supported"), metrics.err)
        let metricsJSON = await invoke(["dns-log", "-m", "-j"], service: h.service)
        XCTAssertEqual(metricsJSON.status, 0, metricsJSON.err)
        XCTAssertTrue(metricsJSON.out.contains("\"loggingActive\""), "no report yet, and the service still answers: " + metricsJSON.out)
        let log = await invoke(["dns-log", "-j"], service: h.service)
        XCTAssertEqual(log.status, 0, log.err)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(log.out.utf8)) as? [Any])?.count, 0, "no entries yet, but the call is answered")
        let geo = try await h.service.trafficGeoSummary(TrafficGeoSummaryQuery())
        XCTAssertEqual(geo.groupBy, .location)
        XCTAssertEqual(geo.totalConnections, 0)
        XCTAssertFalse(geo.databaseAvailable, "no geolocation database in this harness")
    }
}
