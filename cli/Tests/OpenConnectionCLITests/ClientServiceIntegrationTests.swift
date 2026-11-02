import Foundation
import SharedTestSupport
import Testing
import CryptoKit
import PolicyCore
import PolicyService
import PolicyServiceTestSupport
import ProcessIdentityBoundary
import AgentClient
@testable import OpenConnectionCLI
import PolicyWire

private struct FixedKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 9, count: 32)) }
}

/// The CLI against the real policy service over a real code-pinned anonymous XPC listener, through the real `AgentClient`.
/// Like the app's and the service's transport tests it needs host IPC access: synthetic flow, this test process's own audit token, no daemon.
@Suite(.tags(.integration))
struct ClientServiceIntegrationTests {
    private let scratch = ScratchFolder("cli-real-service")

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
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let directory = try scratch.directory()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: FixedKeys())
        _ = try await store.save(sampleConfiguration(), keyIdentifier: "k1", expectedRevision: nil)
        let stored = try await store.load()
        let loaded = try #require(stored)
        let hub = try TrafficStatsHub(
            directory: directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        let coordinator = try PolicyCoordinator(policy: loaded.configuration.policy, observer: hub)
        let settings = EncryptedSettingsStore(url: directory.appendingPathComponent("settings.enc"), keys: FixedKeys(), keyIdentifier: "k1")
        let configuration = try await ConfigurationService(
            store: store, settingsStore: settings, keyIdentifier: "k1", loaded: loaded, activeProfileID: nil, coordinator: coordinator, traffic: hub)
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, configuration: configuration, traffic: hub,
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
    }

    @Test("the commands work against the real service")
    func commandsAgainstTheRealService() async throws {
        let h = try await makeHarness()
        defer { teardown(h) }
        let files = MemoryFiles()
        func go(_ args: [String]) async -> Run { await invoke(args, service: h.service, files: files, now: Date()) }

        // Settings round trip through the encrypted settings store.
        var r = await go(["write-preference", "settings.alert.timeoutSeconds", "42"])
        #expect(r.status == 0, "\(r.err)")
        r = await go(["read-preference", "settings.alert.timeoutSeconds"])
        #expect(r.out == "42\n", "\(r.err)")
        r = await go(["list-preferences"])
        #expect(r.out.contains("settings.alert.timeoutSeconds = 42"), "\(r.out)")

        // Rule groups: the change goes through updateConfiguration and shows in the next listing.
        r = await go(["rulegroup", "-e", "Apple Apps"])
        #expect(r.status == 0, "\(r.err)")
        r = await go(["rulegroup"])
        #expect(r.out.contains("enabled  group      apple"), "\(r.out)")

        // Profiles: runtime activation is reported back by the service.
        r = await go(["profile", "-a", "cafe"])
        #expect(r.status == 0, "\(r.err)")
        r = await go(["profile"])
        #expect(r.out.contains("*  cafe"), "\(r.out)")
        r = await go(["profile", "-d"])
        #expect(r.status == 0, "\(r.err)")

        // Export, change, restore: the backup brings the old state back, with revision checks on both sides.
        r = await go(["export-model", "/backup.json"])
        #expect(r.status == 0, "\(r.err)")
        r = await go(["rulegroup", "-d", "apple", "-d", "blk"])
        #expect(r.status == 0, "\(r.err)")
        r = await go(["restore-model", "--expect-revision", "0", "/backup.json"])
        #expect(r.status == 1, "wrong expected revision is refused")
        r = await go(["restore-model", "/backup.json"])
        #expect(r.status == 0, "\(r.err + r.out)")
        r = await go(["rulegroup"])
        #expect(r.out.contains("enabled  group      apple"), "\(r.out)")
        let backup = try WireCoding.decoder.decode(ModelFile.self, from: #require(files["/backup.json"]))
        #expect(backup.configuration.policy.rules.count == 3)
        r = await go(["restore-model", "-l", "/backup.json"])
        #expect(r.out.contains("user 501"), "\(r.out)")

        // Traffic and history: one prompted flow shows up as a pending decision in statistics and an entry only once it is decided.
        let decision = try await h.coordinator.evaluate(h.flow, principal: h.principal)
        guard case .pending = decision else {
            Issue.record("expected a prompt")
            return
        }
        r = await go(["log-traffic"])
        #expect(r.status == 0, "\(r.err)")
        #expect(r.out.contains("Totals:"), "\(r.out)")
        r = await go(["log-traffic", "-b", "2020-01-01", "-j"])
        #expect(r.status == 0, "\(r.err)")
        #expect(try JSONSerialization.jsonObject(with: Data(r.out.utf8)) is [Any])
        r = await go(["log", "-l", "1h", "-j"])
        #expect(r.status == 0, "\(r.err)")
        #expect(try JSONSerialization.jsonObject(with: Data(r.out.utf8)) is [Any])

        // Restrictions and the host-dependent commands.
        r = await go(["restrictions", "-j"])
        #expect(r.status == 0, "\(r.err)")
        #expect(try JSONDecoder().decode(SettingsCommands.Report.self, from: Data(r.out.utf8)).userID == h.principal.userID)
        r = await go(["update-rule-groups"])
        #expect(r.status == 1)
        #expect(r.err.contains("does not provide"), "no subscription scheduler in this harness: \(r.err)")
        r = await go(["capture-traffic", "/bin/ls"])
        #expect(r.status == 3)

        // A stale write: a second writer moves the revision between this tool's read and write.
        let revisions = try await h.service.revisions()
        _ = try await h.service.updateConfiguration(ConfigurationChange(expectedRevision: revisions.revision, operations: [.setOperationMode(.silentDeny)]))
        do {
            _ = try await h.service.updateConfiguration(
                ConfigurationChange(expectedRevision: revisions.revision, operations: [.setOperationMode(.interactive)]))
            Issue.record("stale revision accepted")
        } catch { #expect(Format.describe(error).contains("changed meanwhile"), "\(Format.describe(error))") }
    }

    /// Pins invariants.md K11 and X47: `dns-log`, `dns-log -m` and the geo summary reach the real service through `ClientService` and
    /// `AgentClient` (BUG-CLI-01, fixed in wave 0). None of them answers "not supported" when the service has the calls.
    @Test("the DNS and geo calls reach the real service through ClientService")
    func dnsAndGeoCallsReachTheRealServiceThroughClientService() async throws {
        let h = try await makeHarness(dnsTelemetry: DNSTelemetryHub())
        defer { teardown(h) }
        let metrics = await invoke(["dns-log", "-m"], service: h.service)
        #expect(metrics.status == 0, "\(metrics.err)")
        #expect(!metrics.err.contains("not supported"), "\(metrics.err)")
        let metricsJSON = await invoke(["dns-log", "-m", "-j"], service: h.service)
        #expect(metricsJSON.status == 0, "\(metricsJSON.err)")
        #expect(metricsJSON.out.contains("\"loggingActive\""), "no report yet, and the service still answers: \(metricsJSON.out)")
        let log = await invoke(["dns-log", "-j"], service: h.service)
        #expect(log.status == 0, "\(log.err)")
        #expect((try JSONSerialization.jsonObject(with: Data(log.out.utf8)) as? [Any])?.count == 0, "no entries yet, but the call is answered")
        let geo = try await h.service.trafficGeoSummary(TrafficGeoSummaryQuery())
        #expect(geo.groupBy == .location)
        #expect(geo.totalConnections == 0)
        #expect(!geo.databaseAvailable, "no geolocation database in this harness")
    }
}
