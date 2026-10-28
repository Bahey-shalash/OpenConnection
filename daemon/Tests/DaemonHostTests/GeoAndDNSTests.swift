import XCTest
import Foundation
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import GeoLookup
import TrafficStats
import ConnectionHistory
@testable import DaemonHost

// MARK: fixtures

private enum GeoFixture {
    static let csv = """
        0.0.0.0,0.255.255.255,ZZ,ZZ,,,0,0
        198.51.100.0,198.51.100.255,EU,CH,Zurich,Zurich,47.3769,8.5417
        203.0.113.0,203.0.113.255,AS,JP,Tokyo,Tokyo,35.6895,139.692
        ::,1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,ZZ,ZZ,,,0,0
        2001:db8::,2001:db8:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,50.1109,8.68213

        """
    static func metadata(_ month: String = "2027-01") -> GeoMetadata {
        GeoMetadata(
            sourceURL: "https://download.db-ip.com/free/dbip-city-lite-\(month).csv.gz", sourceFileName: "x.csv.gz",
            sourceSHA256: String(repeating: "cd", count: 32), datasetMonth: month)
    }
    static func database(city: String = "Zurich", month: String = "2027-01") throws -> Data {
        let builder = GeoDatabaseBuilder(metadata: metadata(month))
        try builder.append(Data(csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,\(city)").utf8))
        return try builder.finish().file
    }
    static func gzip(_ text: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "-n"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let writer = input.fileHandleForWriting
        DispatchQueue.global().async {
            writer.write(Data(text.utf8))
            try? writer.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
    static func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/daemon-geo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
}

private final class DownloadStub: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var chunks = 1
        var fail = false
    }
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Reply)?
    nonisolated(unsafe) static var seen: [URL] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request.url!)
        let h = Self.handler
        Self.lock.unlock()
        guard let reply = h?(request), let url = request.url, !reply.fail else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        if (300..<400).contains(reply.status), let location = reply.headers["Location"], let target = URL(string: location) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let size = max(1, reply.body.count / max(1, reply.chunks))
        var offset = 0
        while offset < reply.body.count {
            let end = min(reply.body.count, offset + size)
            client?.urlProtocol(self, didLoad: reply.body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func reset(_ h: @escaping @Sendable (URLRequest) -> Reply) {
        lock.lock()
        handler = h
        seen = []
        lock.unlock()
    }
    static var requests: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
}

private final class FakeDownloader: GeoDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var served: [String: Data] = [:]
    private(set) var requested: [URL] = []
    func serve(_ month: String, _ data: Data) { lock.withLock { served[month] = data } }
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        let data = lock.withLock { () -> Data? in
            requested.append(url)
            return served[String(url.lastPathComponent.dropFirst("dbip-city-lite-".count).prefix(7))]
        }
        guard let data else { throw GeoError.notFound }
        try data.write(to: destination)
    }
}

private func lowFloors() -> GeoUpdatePolicy {
    var p = GeoUpdatePolicy()
    p.minimumIPv4Ranges = 3
    p.minimumIPv6Ranges = 2
    return p
}

// MARK: provider, downloader, scheduler

final class GeoSupportTests: XCTestCase, @unchecked Sendable {
    func testProviderAnswersFromTheInstalledFileAndFollowsAReload() throws {
        let folder = try GeoFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try GeoDatabaseStore(directory: folder.appendingPathComponent("geo"))
        let provider = GeoDatabaseProvider(store: store)
        XCTAssertFalse(provider.hasDatabase)
        XCTAssertNil(provider.location(forAddress: "198.51.100.5"))
        XCTAssertNil(provider.attribution)
        XCTAssertFalse(provider.reload(), "nothing installed yet")
        try GeoFixture.database(city: "Alpha").write(to: store.currentURL)
        XCTAssertTrue(provider.reload())
        let place = provider.location(forAddress: "198.51.100.5")
        XCTAssertEqual(
            place,
            TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Alpha", latitude: 47.3769, longitude: 8.5417))
        XCTAssertNil(provider.location(forAddress: "192.0.2.1"))
        XCTAssertNil(provider.location(forAddress: "0.0.0.1"))
        XCTAssertEqual(provider.location(forAddress: "2001:db8::5")?.city, "Frankfurt")
        XCTAssertEqual(provider.attribution, "IP Geolocation by DB-IP")
        XCTAssertEqual(provider.attributionURL, "https://db-ip.com")
        // a damaged replacement is not adopted
        try Data("broken".utf8).write(to: store.currentURL)
        XCTAssertFalse(provider.reload())
        XCTAssertEqual(provider.location(forAddress: "198.51.100.5")?.city, "Alpha", "the loaded database stays in use")
    }

    func testDownloaderStoresAFileAndRefusesEverythingElse() async throws {
        let folder = try GeoFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = URLSessionGeoDownloader(protocolClasses: [DownloadStub.self])
        let url = try XCTUnwrap(GeoSource.downloadURL(month: "2027-01"))
        let target = folder.appendingPathComponent("out.gz")
        let body = Data((0..<50_000).map { UInt8($0 % 251) })
        DownloadStub.reset { _ in .init(body: body, chunks: 7) }
        try await downloader.download(url, to: target, maximumBytes: 1_000_000)
        XCTAssertEqual(try Data(contentsOf: target), body)
        XCTAssertEqual(DownloadStub.requests, [url])
        func expect(_ error: GeoError, _ reply: DownloadStub.Reply, max: Int64 = 1_000_000, line: UInt = #line) async {
            DownloadStub.reset { _ in reply }
            try? FileManager.default.removeItem(at: target)
            do {
                try await downloader.download(url, to: target, maximumBytes: max)
                XCTFail("expected \(error)", line: line)
            } catch let thrown as GeoError { XCTAssertEqual(thrown, error, line: line) } catch { XCTFail("\(error)", line: line) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "nothing is left behind", line: line)
        }
        await expect(.notFound, .init(status: 404))
        await expect(.downloadFailed("HTTP status 500"), .init(status: 500, body: Data("oops".utf8)))
        await expect(.downloadFailed("HTTP status 304"), .init(status: 304))
        await expect(.downloadRefused("redirect refused"), .init(status: 302, headers: ["Location": "https://evil.example/file.gz"]))
        await expect(.downloadRefused("larger than 1000 bytes"), .init(headers: ["Content-Length": "5000"], body: body), max: 1_000)
        await expect(.downloadRefused("larger than 1000 bytes"), .init(body: body, chunks: 50), max: 1_000)
        await expect(.downloadFailed("network error \(URLError.cannotConnectToHost.rawValue)"), .init(fail: true))
        // addresses outside the DB-IP host never reach the network
        DownloadStub.reset { _ in .init(body: body) }
        for bad in [
            "http://download.db-ip.com/free/x.csv.gz", "https://example.com/x.csv.gz", "https://download.db-ip.com.evil.example/x",
            "https://user@download.db-ip.com/x", "file:///etc/passwd"
        ] {
            do {
                try await downloader.download(URL(string: bad)!, to: target, maximumBytes: 1_000_000)
                XCTFail(bad)
            } catch let error as GeoError { XCTAssertEqual(error, .downloadRefused("only https://download.db-ip.com is allowed"), bad) }
        }
        XCTAssertTrue(DownloadStub.requests.isEmpty)
    }

    func testSchedulerChecksAfterTheStartDelayInstallsAndNotifies() async throws {
        let folder = try GeoFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = TestClock()
        let timer = ManualTimer()
        let downloader = FakeDownloader()
        let store = try GeoDatabaseStore(directory: folder.appendingPathComponent("geo"))
        let provider = GeoDatabaseProvider(store: store)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: { clock.now }, policy: lowFloors())
        let scheduler = GeoUpdateScheduler(updater: updater, provider: provider, clock: { clock.now }, timer: timer, startDelay: 100, checkInterval: 3_600)
        let installed = Counter()
        await scheduler.setInstalledHandler { installed.bump() }
        downloader.serve("2027-01", try GeoFixture.gzip(GeoFixture.csv))
        await scheduler.start()
        await scheduler.start()
        let waiting = await waitUntil { await timer.sleeping == 1 }
        XCTAssertTrue(waiting, "waits for the start delay first")
        XCTAssertTrue(downloader.requested.isEmpty)
        await timer.fire()
        let done = await waitUntil { await scheduler.lastOutcome != nil }
        XCTAssertTrue(done)
        guard case .installed(let month, _, _)? = await scheduler.lastOutcome else { return XCTFail("\(String(describing: await scheduler.lastOutcome))") }
        XCTAssertEqual(month, "2027-01")
        XCTAssertEqual(installed.value, 1)
        XCTAssertEqual(provider.location(forAddress: "198.51.100.5")?.city, "Zurich")
        // the next check finds nothing due and does not touch the network
        let again = await waitUntil { await timer.sleeping == 1 }
        XCTAssertTrue(again)
        await timer.fire()
        let second = await waitUntil { await scheduler.checks == 2 }
        XCTAssertTrue(second)
        let outcome = await scheduler.lastOutcome
        XCTAssertEqual(outcome, .upToDate(month: "2027-01"))
        XCTAssertEqual(downloader.requested.count, 1)
        // a month later the same schedule fetches the new file, keeps the old one as the previous
        clock.advance(40 * 86_400)
        downloader.serve("2027-02", try GeoFixture.gzip(GeoFixture.csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,Bern")))
        let waiting2 = await waitUntil { await timer.sleeping == 1 }
        XCTAssertTrue(waiting2)
        await timer.fire()
        let third = await waitUntil { await scheduler.checks == 3 }
        XCTAssertTrue(third)
        XCTAssertEqual(provider.location(forAddress: "198.51.100.5")?.city, "Bern")
        XCTAssertEqual(installed.value, 2)
        XCTAssertEqual(try GeoDatabase(contentsOf: store.previousURL).lookup("198.51.100.5")?.city, "Zurich")
        XCTAssertEqual(store.state().installed?.datasetMonth, "2027-02")
        await scheduler.stop()
        let running = await scheduler.isRunning
        XCTAssertFalse(running)
    }

    /// Regression: a stop that came before the loop created its sleeper used to wait out the whole start delay, hanging the
    /// daemon's shutdown (seen as an intermittent hang of DaemonFeatureTests).
    func testStopRightAfterStartReturnsWithoutWaitingOutTheDelay() async throws {
        let folder = try GeoFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try GeoDatabaseStore(directory: folder.appendingPathComponent("geo"))
        let scheduler = GeoUpdateScheduler(
            updater: GeoDatabaseUpdater(store: store, downloader: FakeDownloader(), policy: lowFloors()),
            provider: GeoDatabaseProvider(store: store), startDelay: 120)
        for _ in 0..<20 {
            let began = Date()
            await scheduler.start()
            await scheduler.stop()
            XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        }
    }

    func testSchedulerKeepsRunningAfterAFailureAndCheckNowForces() async throws {
        let folder = try GeoFixture.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = TestClock()
        let downloader = FakeDownloader()
        let store = try GeoDatabaseStore(directory: folder.appendingPathComponent("geo"))
        let provider = GeoDatabaseProvider(store: store)
        let scheduler = GeoUpdateScheduler(
            updater: GeoDatabaseUpdater(store: store, downloader: downloader, clock: { clock.now }, policy: lowFloors()), provider: provider,
            clock: { clock.now }, timer: ManualTimer())
        // nothing is published
        let first = await scheduler.checkNow()
        XCTAssertEqual(first, .notPublished)
        downloader.serve("2027-01", Data("not gzip".utf8))
        let forced = await scheduler.checkNow(force: true)
        guard case .failed = forced else { return XCTFail("\(forced)") }
        XCTAssertFalse(provider.hasDatabase)
        downloader.serve("2027-01", try GeoFixture.gzip(GeoFixture.csv))
        let good = await scheduler.checkNow(force: true)
        guard case .installed = good else { return XCTFail("\(good)") }
        XCTAssertTrue(provider.hasDatabase)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

// MARK: settings

final class GeoSettingsTests: XCTestCase {
    private func json(_ extra: [String: Any] = [:]) throws -> DaemonSettings {
        var object: [String: Any] = [
            "providerTeam": "A1B2C3D4E5", "providerBundleIdentifier": "local.openconnection.provider", "agentTeam": "A1B2C3D4E5",
            "agentBundleIdentifier": "local.openconnection.agent",
            "providerMachService": "local.openconnection.provider", "agentMachService": "local.openconnection.agent",
            "configurationPath": "/var/oc/configuration.enc",
            "historyPath": "/var/oc/history.enc", "keychainAccount": "master-v1", "keyIdentifier": "configuration-v1", "historySaveIntervalSeconds": 30
        ]
        for (key, value) in extra { object[key] = value }
        return try JSONDecoder().decode(DaemonSettings.self, from: JSONSerialization.data(withJSONObject: object))
    }
    func testDefaultsAndValidation() throws {
        let plain = try json()
        XCTAssertNil(plain.geoEnabled)
        XCTAssertEqual(plain.resolvedGeoPath, "/var/oc/configuration.enc.geo")
        try plain.validate()
        let custom = try json([
            "geoPath": "/var/oc/geo", "geoSeedPath": "/Applications/OpenConnection.app/Contents/Library/LaunchServices/geoip.ocgeo", "geoEnabled": true,
            "geoUpdatesEnabled": false
        ])
        try custom.validate()
        XCTAssertEqual(custom.resolvedGeoPath, "/var/oc/geo")
        XCTAssertEqual(custom.geoUpdatesEnabled, false)
        for bad in [
            ["geoPath": "relative/geo"], ["geoPath": "/var/oc/configuration.enc"], ["geoPath": "/var/oc/history.enc"],
            ["geoPath": "/var/oc/history.enc.traffic/geo"],
            ["geoPath": "/var/oc/configuration.enc.subscriptions/geo"], ["geoSeedPath": "seed.ocgeo"]
        ] as [[String: Any]] {
            XCTAssertThrowsError(try json(bad).validate(), "\(bad)")
        }
    }
    func testLifecycleServiceSettingsRoundTripWithTheGeoOnes() throws {
        let settings = try json([
            "lifecycleMachService": "local.openconnection.policy.lifecycle", "lifecycleTeam": "A1B2C3D4E5",
            "lifecycleBundleIdentifier": "local.openconnection.endpointsecurity", "geoUpdatesEnabled": true
        ])
        try settings.validate()
        let again = try JSONDecoder().decode(DaemonSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertEqual(again.lifecycleMachService, "local.openconnection.policy.lifecycle")
        XCTAssertEqual(again.geoUpdatesEnabled, true)
    }
}

// MARK: host integration

final class GeoAndDNSHostTests: XCTestCase, @unchecked Sendable {
    private struct Host {
        var folder: URL
        var runtime: DaemonRuntime
        var clock: TestClock
        var listeners: ListenerOverride
        var geoTimer: ManualTimer
        var downloader: FakeDownloader
    }
    private func host(seed: Data? = nil, allow: [String] = [], extra: ((inout [String: Any]) -> Void)? = nil) async throws -> Host {
        let folder = try GeoFixture.folder()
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
        let geoTimer = ManualTimer()
        let downloader = FakeDownloader()
        let environment = HostEnvironment(
            clock: { clock.now }, timer: ManualTimer(), subscriptionTimer: ManualTimer(), networkSource: FakePathSource(), wifiNames: FakeWiFi(names: [:]),
            generationCounter: InMemoryGenerationCounter(), originClassifier: FixedClientOrigin(.direct),
            geoDownloader: downloader, geoTimer: geoTimer, geoStartDelay: 10, geoCheckInterval: 3_600, geoPolicy: lowFloors())
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let listeners = ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
        try await runtime.start(listeners: listeners)
        return Host(folder: folder, runtime: runtime, clock: clock, listeners: listeners, geoTimer: geoTimer, downloader: downloader)
    }
    private func connection(_ endpoint: NSXPCListenerEndpoint, _ pin: PeerCodePin, _ type: Protocol, receiver: (any AgentChangeReceiver)? = nil)
        -> NSXPCConnection
    {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: type)
        if let receiver {
            connection.exportedInterface = NSXPCInterface(with: AgentChangeReceiver.self)
            connection.exportedObject = receiver
        }
        connection.resume()
        return connection
    }
    private func agentCall<T: Decodable>(
        _ type: T.Type, _ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> T {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? AgentRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            send(proxy) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        return try ConfigurationWire.decoder.decode(type, from: data)
    }
    /// Admits a flow of the test process to `address` through the provider role; the allow rule makes it a recorded connection.
    private func admit(_ h: Host, _ address: String, bytesIn: UInt64 = 0) async throws {
        let provider = connection(h.listeners.provider.endpoint, h.listeners.providerPin, ProviderRPC.self)
        defer { provider.invalidate() }
        let id = UUID()
        let envelope = ProviderFlowEnvelope(
            id: id, sourceAppAuditToken: try AuditProcessIdentity.currentProcessAuditToken(), direction: .outgoing, transport: .tcp, remoteAddress: address,
            remotePort: 443, observedAt: h.clock.now)
        let payload = try JSONEncoder().encode(envelope)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = provider.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? ProviderRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            proxy.evaluate(payload: payload) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        XCTAssertEqual(try JSONDecoder().decode(ProviderEvaluation.self, from: data).decision?.action, .allow)
        if bytesIn > 0 {
            let report = try JSONEncoder().encode(
                ProviderReport(
                    flowID: id, disposition: .allow,
                    observation: TrafficObservation(sequence: 1, observedAt: h.clock.now, sent: 10, received: bytesIn, closed: false)))
            let ok: Bool = await withCheckedContinuation { continuation in
                guard let proxy = provider.remoteObjectProxyWithErrorHandler({ _ in continuation.resume(returning: false) }) as? ProviderRPC else {
                    return continuation.resume(returning: false)
                }
                proxy.report(payload: report) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(ok)
        }
        await h.runtime.traffic.drain()
    }

    func testSeedDatabaseFeedsLocationsAndTheMapSummaryAndAnUpdateReplacesIt() async throws {
        let h = try await host(seed: try GeoFixture.database(city: "Seeded"), allow: ["198.51.100.9", "203.0.113.9", "10.0.0.8"])
        defer {
            Task { try? await h.runtime.stop() }
            try? FileManager.default.removeItem(at: h.folder)
        }
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer { agent.invalidate() }
        try await admit(h, "198.51.100.9", bytesIn: 1_000)
        try await admit(h, "203.0.113.9")
        try await admit(h, "10.0.0.8")
        let rows = try await agentCall([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? ConfigurationWire.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        XCTAssertEqual(rows.first { $0.remoteAddress == "198.51.100.9" }?.location?.city, "Seeded")
        XCTAssertEqual(rows.first { $0.remoteAddress == "203.0.113.9" }?.location?.countryCode, "JP")
        XCTAssertEqual(rows.first { $0.remoteAddress == "10.0.0.8" }?.location, .local)
        let summary = try await agentCall(TrafficGeoSummary.self, agent) {
            $0.trafficGeoSummary?(payload: (try? ConfigurationWire.encoder.encode(TrafficGeoSummaryQuery(groupBy: .country))) ?? Data(), withReply: $1)
        }
        XCTAssertTrue(summary.databaseAvailable)
        XCTAssertEqual(summary.attribution, "IP Geolocation by DB-IP")
        XCTAssertEqual(Set(summary.groups.map(\.key)), ["CH", "JP", "local"])
        XCTAssertEqual(summary.groups.first { $0.key == "CH" }?.bytesIn, 1_000)
        let status = await h.runtime.status()
        XCTAssertEqual(status.geo?.installed?.datasetMonth, "2027-01", "the seed was installed into the daemon's own directory")
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: h.runtime.geoStore!.currentURL.path).path))

        // the schedule: after the start delay the next month's file is fetched, verified, swapped in
        h.clock.advance(40 * 86_400)
        h.downloader.serve("2027-02", try GeoFixture.gzip(GeoFixture.csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,Updated")))
        let sleeping = await waitUntil { await h.geoTimer.sleeping == 1 }
        XCTAssertTrue(sleeping)
        await h.geoTimer.fire()
        let swapped = await waitUntil { h.runtime.geo?.location(forAddress: "198.51.100.9")?.city == "Updated" }
        XCTAssertTrue(swapped)
        let after = try await agentCall([TrafficConnectionRow].self, agent) {
            $0.trafficConnections(payload: (try? ConfigurationWire.encoder.encode(TrafficConnectionsQuery())) ?? Data(), withReply: $1)
        }
        XCTAssertEqual(after.first { $0.remoteAddress == "198.51.100.9" }?.location?.city, "Updated")
        let state = await h.runtime.status().geo
        XCTAssertEqual(state?.installed?.datasetMonth, "2027-02")
        XCTAssertEqual(state?.previous?.datasetMonth, "2027-01")
        XCTAssertEqual(state?.installed?.sourceURL, "https://download.db-ip.com/free/dbip-city-lite-2027-02.csv.gz")
        XCTAssertEqual(state?.installed?.sourceSHA256.count, 64)
    }

    func testWithoutAnyDatabaseOnlyLocalNetworkIsPlacedAndSwitchesTurnItOff() async throws {
        let h = try await host(allow: ["198.51.100.9", "192.168.0.8"])
        defer {
            Task { try? await h.runtime.stop() }
            try? FileManager.default.removeItem(at: h.folder)
        }
        XCTAssertFalse(h.runtime.geo?.hasDatabase ?? true)
        try await admit(h, "198.51.100.9")
        try await admit(h, "192.168.0.8")
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer { agent.invalidate() }
        let summary = try await agentCall(TrafficGeoSummary.self, agent) {
            $0.trafficGeoSummary?(payload: (try? ConfigurationWire.encoder.encode(TrafficGeoSummaryQuery())) ?? Data(), withReply: $1)
        }
        XCTAssertFalse(summary.databaseAvailable)
        XCTAssertEqual(summary.groups.map(\.key), ["local"])
        // the first scheduled check finds nothing published; the daemon keeps running
        let sleeping = await waitUntil { await h.geoTimer.sleeping == 1 }
        XCTAssertTrue(sleeping)
        try await h.runtime.stop()

        let off = try await host(extra: { $0["geoEnabled"] = false })
        defer {
            Task { try? await off.runtime.stop() }
            try? FileManager.default.removeItem(at: off.folder)
        }
        XCTAssertNil(off.runtime.geo)
        XCTAssertNil(off.runtime.geoUpdates)
        let status = await off.runtime.status()
        XCTAssertNil(status.geo)

        let frozen = try await host(seed: try GeoFixture.database(), extra: { $0["geoUpdatesEnabled"] = false })
        defer {
            Task { try? await frozen.runtime.stop() }
            try? FileManager.default.removeItem(at: frozen.folder)
        }
        XCTAssertNotNil(frozen.runtime.geo)
        XCTAssertNil(frozen.runtime.geoUpdates, "no scheduler: the download host is never contacted")

        let unset = try await host(seed: try GeoFixture.database(), extra: { $0.removeValue(forKey: "geoUpdatesEnabled") })
        defer {
            Task { try? await unset.runtime.stop() }
            try? FileManager.default.removeItem(at: unset.folder)
        }
        XCTAssertNotNil(unset.runtime.geo)
        XCTAssertNil(unset.runtime.geoUpdates, "updates are off unless the settings turn them on")
    }

    func testDNSTelemetryFlowsFromTheProviderRoleToAgentsThroughTheHost() async throws {
        let h = try await host()
        defer {
            Task { try? await h.runtime.stop() }
            try? FileManager.default.removeItem(at: h.folder)
        }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let provider = connection(h.listeners.provider.endpoint, h.listeners.providerPin, ProviderRPC.self)
        let agent = connection(h.listeners.agent.endpoint, h.listeners.agentPin, AgentRPC.self)
        defer {
            agent.invalidate()
            provider.invalidate()
        }
        func providerCall<T: Decodable>(_ type: T.Type, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> T {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                guard let proxy = provider.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? ProviderRPC else {
                    return continuation.resume(throwing: ServiceReplyError.unavailable)
                }
                send(proxy) { data, error in
                    if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
                }
            }
            return try ConfigurationWire.decoder.decode(type, from: data)
        }
        var record = DNSLogRecord(
            time: h.clock.now, appAuditToken: token, name: "host.example", queryType: "A", outcome: .answered, resolverRole: .primary, resolver: "9.9.9.9:853",
            dnsProtocol: "tls")
        record.answerSummary = "A 192.0.2.1"
        let batch = try ConfigurationWire.encoder.encode(DNSLogBatch(entries: [record]))
        let metrics = try ConfigurationWire.encoder.encode(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: h.clock.now, queryCount: 1)))
        // nobody watches: the ack says so, and the log request below switches it on
        let first = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSMetrics(payload: metrics, withReply: $1) }
        XCTAssertFalse(first.loggingActive)
        let empty = try await agentCall(DNSLogResult.self, agent) {
            $0.dnsLog?(payload: (try? ConfigurationWire.encoder.encode(DNSLogFilter())) ?? Data(), limit: 10, withReply: $1)
        }
        XCTAssertTrue(empty.entries.isEmpty)
        let second = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSMetrics(payload: metrics, withReply: $1) }
        XCTAssertTrue(second.loggingActive)
        let accepted = try await providerCall(DNSTelemetryAck.self) { $0.sendDNSLogEntries(payload: batch, withReply: $1) }
        XCTAssertEqual(accepted.accepted, 1)
        let log = try await agentCall(DNSLogResult.self, agent) {
            $0.dnsLog?(payload: (try? ConfigurationWire.encoder.encode(DNSLogFilter())) ?? Data(), limit: 10, withReply: $1)
        }
        XCTAssertEqual(log.entries.map(\.name), ["host.example"])
        XCTAssertEqual(log.entries.first?.userID, geteuid())
        let snapshot = try await agentCall(DNSMetricsSnapshot.self, agent) { $0.dnsMetrics?(withReply: $1) }
        XCTAssertEqual(snapshot.report?.summaryMetrics.queryCount, 1)
        XCTAssertEqual(h.runtime.dnsTelemetry.entryCount, 1)
        // a restart of the service empties it: nothing is persisted
        try await h.runtime.stop()
        let filesLeft = try FileManager.default.contentsOfDirectory(atPath: h.folder.path)
        XCTAssertFalse(filesLeft.contains { $0.localizedCaseInsensitiveContains("dns") }, "\(filesLeft)")
    }
}
