import Foundation
import GeoLookup
import PolicyCore
import PolicyService
import PolicyWire
import PolicyWireTestSupport
import ProcessIdentityBoundary
import Testing
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// A started host that serves the geolocation database from a seed and updates it from a scripted download host.
struct GeoHost {
    var folder: URL
    var runtime: DaemonRuntime
    var clock: TestClock
    var listeners: ListenerOverride
    var downloader: FakeDownloader
}

extension DaemonRuntimeIntegrationTests {
    func geoHost(
        seed: Data? = nil, allow: [String] = [], forgetSystemNames: (@Sendable () -> Void)? = nil, extra: ((inout [String: Any]) -> Void)? = nil
    ) async throws -> GeoHost {
        let folder = try scratch.privateDirectory()
        var json: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": folder.appendingPathComponent("configuration.enc").path, "historyPath": folder.appendingPathComponent("history.enc").path,
            "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30, "geoUpdatesEnabled": true
        ]
        if let seed {
            let url = folder.appendingPathComponent("seed.ocgeo")
            try seed.write(to: url)
            json["geoSeedPath"] = url.path
        }
        extra?(&json)
        let settings = try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: json))
        let keys = try KeychainKeyProvider(account: settings.keychainAccount, keyIdentifier: settings.keyIdentifier, backend: FixedKeychain())
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: keys).save(
            Configuration(policy: Policy(rules: allow.map { Rule(id: "allow-\($0)", action: .allow, destination: Destination(.ip, $0)) })),
            keyIdentifier: settings.keyIdentifier, expectedRevision: nil)
        let clock = TestClock()
        let downloader = FakeDownloader()
        var environment = HostEnvironment.testing(clock: clock)
        environment.networkSource = FakePathSource()
        environment.wifiNames = FakeWiFi(names: [:])
        environment.generationCounter = InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        environment.geoDownloader = downloader
        environment.forgetSystemNames = forgetSystemNames
        environment.geoStartDelay = 10
        environment.geoCheckInterval = 3_600
        environment.geoPolicy = GeoFixture.lowFloors()
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        let listeners = try overrideListeners()
        try await runtime.start(listeners: listeners)
        return GeoHost(folder: folder, runtime: runtime, clock: clock, listeners: listeners, downloader: downloader)
    }

    /// Admits a flow of the test process to `address` through the provider role; the allow rule makes it a recorded connection.
    func admit(_ h: GeoHost, _ address: String, bytesIn: UInt64 = 0) async throws {
        let provider = connection(h.listeners.provider.endpoint, h.listeners.providerPin, ProviderRPC.self)
        defer { provider.invalidate() }
        let id = UUID()
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, observedAt: h.clock.now)
        let payload = try WireCoding.encoder.encode(envelope)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = provider.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? ProviderRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            proxy.evaluate(payload: payload) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: data).decision?.action == .allow)
        if bytesIn > 0 {
            let report = try WireCoding.encoder.encode(
                ProviderReport(
                    flowID: id, disposition: .allow,
                    observation: TrafficObservation(sequence: 1, observedAt: h.clock.now, sent: 10, received: bytesIn, closed: false)))
            let ok: Bool = await withCheckedContinuation { continuation in
                guard let proxy = provider.remoteObjectProxyWithErrorHandler({ _ in continuation.resume(returning: false) }) as? ProviderRPC else {
                    return continuation.resume(returning: false)
                }
                proxy.report(payload: report) { continuation.resume(returning: $0) }
            }
            #expect(ok)
        }
        await h.runtime.traffic.drain()
    }

    private func connections(_ agent: NSXPCConnection) async throws -> [TrafficConnectionRow] {
        try await agentCall([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? WireCoding.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
    }

    @Test("a seed database feeds locations and the map summary and an update replaces it")
    func seedDatabaseFeedsLocationsAndTheMapSummaryAndAnUpdateReplacesIt() async throws {
        let h = try await geoHost(seed: try GeoFixture.database(city: "Seeded"), allow: ["198.51.100.9", "203.0.113.9", "10.0.0.8"])
        defer { Task { try? await h.runtime.stop() } }
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer { agent.invalidate() }
        try await admit(h, "198.51.100.9", bytesIn: 1_000)
        try await admit(h, "203.0.113.9")
        try await admit(h, "10.0.0.8")
        let rows = try await connections(agent)
        #expect(rows.first { $0.remoteAddress == "198.51.100.9" }?.location?.city == "Seeded")
        #expect(rows.first { $0.remoteAddress == "203.0.113.9" }?.location?.countryCode == "JP")
        #expect(rows.first { $0.remoteAddress == "10.0.0.8" }?.location == .local)
        let summary = try await agentCall(TrafficGeoSummary.self, agent) {
            $0.trafficGeoSummary?(payload: (try? WireCoding.encoder.encode(TrafficGeoSummaryQuery(groupBy: .country))) ?? Data(), withReply: $1)
        }
        #expect(summary.databaseAvailable)
        #expect(summary.attribution == "IP Geolocation by DB-IP")
        #expect(Set(summary.groups.map(\.key)) == ["CH", "JP", "local"])
        #expect(summary.groups.first { $0.key == "CH" }?.bytesIn == 1_000)
        let status = await h.runtime.status()
        #expect(status.geo?.installed?.datasetMonth == "2027-01", "the seed was installed into the daemon's own directory")
        #expect(FileManager.default.fileExists(atPath: URL(fileURLWithPath: h.runtime.geoStore!.currentURL.path).path))

        // the schedule: after the start delay the next month's file is fetched, verified, swapped in
        h.downloader.serve("2027-02", try GeoFixture.gzip(GeoFixture.csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,Updated")))
        await h.runtime.settled(on: h.clock)
        h.clock.advance(40 * 86_400)
        await h.runtime.settled(on: h.clock)
        #expect(h.runtime.geo?.location(forAddress: "198.51.100.9")?.city == "Updated")
        let after = try await connections(agent)
        #expect(after.first { $0.remoteAddress == "198.51.100.9" }?.location?.city == "Updated")
        let state = await h.runtime.status().geo
        #expect(state?.installed?.datasetMonth == "2027-02")
        #expect(state?.previous?.datasetMonth == "2027-01")
        #expect(state?.installed?.sourceURL == "https://download.db-ip.com/free/dbip-city-lite-2027-02.csv.gz")
        #expect(state?.installed?.sourceSHA256.count == 64)
    }

    @Test("without any database only local network is placed and the switches turn it off")
    func withoutAnyDatabaseOnlyLocalNetworkIsPlacedAndTheSwitchesTurnItOff() async throws {
        let h = try await geoHost(allow: ["198.51.100.9", "192.168.0.8"])
        defer { Task { try? await h.runtime.stop() } }
        #expect(!(h.runtime.geo?.hasDatabase ?? true))
        try await admit(h, "198.51.100.9")
        try await admit(h, "192.168.0.8")
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer { agent.invalidate() }
        let summary = try await agentCall(TrafficGeoSummary.self, agent) {
            $0.trafficGeoSummary?(payload: (try? WireCoding.encoder.encode(TrafficGeoSummaryQuery())) ?? Data(), withReply: $1)
        }
        #expect(!summary.databaseAvailable)
        #expect(summary.groups.map(\.key) == ["local"])
        // the first scheduled check finds nothing published; the daemon keeps running
        h.clock.advance(10)
        await h.runtime.settled(on: h.clock)
        let outcome = await h.runtime.geoUpdates?.lastOutcome
        #expect(outcome == .notPublished)
        try await h.runtime.stop()

        let off = try await geoHost(extra: { $0["geoEnabled"] = false })
        defer { Task { try? await off.runtime.stop() } }
        #expect(off.runtime.geo == nil)
        #expect(off.runtime.geoUpdates == nil)
        let status = await off.runtime.status()
        #expect(status.geo == nil)

        let frozen = try await geoHost(seed: try GeoFixture.database(), extra: { $0["geoUpdatesEnabled"] = false })
        defer { Task { try? await frozen.runtime.stop() } }
        #expect(frozen.runtime.geo != nil)
        #expect(frozen.runtime.geoUpdates == nil, "no scheduler: the download host is never contacted")

        let unset = try await geoHost(seed: try GeoFixture.database(), extra: { $0.removeValue(forKey: "geoUpdatesEnabled") })
        defer { Task { try? await unset.runtime.stop() } }
        #expect(unset.runtime.geo != nil)
        #expect(unset.runtime.geoUpdates == nil, "updates are off unless the settings turn them on")
    }
}
