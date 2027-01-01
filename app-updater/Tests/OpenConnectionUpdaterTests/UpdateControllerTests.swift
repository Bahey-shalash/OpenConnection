import Clocks
import CryptoKit
import FileSystemPort
import Foundation
import HTTPTransport
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// The controller over a scripted network, an in-memory preference store (or one on a file) and real file operations in a scratch folder.
/// Topics are split by file: `+Stage`, `+Install`, `+Rollback` and `+StateFile`; this file holds the fixture and the feed check.
struct UpdateControllerTests {
    let key = Curve25519.Signing.PrivateKey()
    let feedURL = URL(string: "https://updates.example.org/appcast.json")!
    let scratch = ScratchFolder("updater")
    let root: URL
    let installDir: URL
    let running: URL
    let store = InMemoryPreferencesStore()
    let net = ScriptedHTTPTransport()
    let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_100))

    init() throws {
        root = try scratch.directory()
        installDir = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        running = Fixture.makeApp(in: installDir, version: "1.0", build: 10, marker: "old")
    }

    func controller(
        verifier: BundleVerifier = FakeVerifier(), unarchiver: Unarchiver? = nil, fileSystem: any FileSystem = LiveFileSystem(),
        limits: NetworkLimits = NetworkLimits(), os: String = "15.4", store: (any UpdateStateStore)? = nil
    ) throws -> UpdateController {
        var cfg = UpdaterConfiguration(
            feedURL: feedURL, publicKey: PinnedKey(key.publicKey), allowedHosts: ["updates.example.org"],
            runningApp: running, currentVersion: Version("1.0")!, currentBuild: 10, operatingSystem: Version(os)!,
            stagingRoot: root.appendingPathComponent("staging"), backupDirectory: root.appendingPathComponent("backup"))
        cfg.limits = limits
        return UpdateController(
            configuration: cfg, store: store ?? self.store, transport: net, verifier: verifier,
            unarchiver: try unarchiver ?? FakeUnarchiver(source: newApp()), fileSystem: fileSystem, clock: clock)
    }

    func newApp(version: String = "2.0", build: Int = 20, id: String = "org.example.openconnection") throws -> URL {
        let dir = root.appendingPathComponent("built-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Fixture.makeApp(in: dir, id: id, version: version, build: build, marker: "new")
    }

    func serveFeed(_ items: [AppcastItem], date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        net.set(feedURL, .response(status: 200, body: Fixture.feedData(items, key: key, date: date)))
    }

    func serveDownload(_ item: AppcastItem, body: Data = Data("payload".utf8)) {
        net.set(item.downloadURL, .response(status: 200, body: body))
    }

    /// What the staging folder holds, which must be nothing after a refused download.
    func stagingItems() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path)) ?? [] }

    // MARK: check

    @Test("an available update is offered and the check time recorded")
    func availableUpdate() async throws {
        let item = Fixture.item()
        serveFeed([item])
        let r = try await controller().checkForUpdate()
        #expect(r == .available(item))
        #expect(store.load().lastCheck != nil)
    }

    @Test("a feed with an invalid signature is refused")
    func invalidFeedSignatureRefused() async throws {
        net.set(feedURL, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: Curve25519.Signing.PrivateKey())))
        let c = try controller()
        #expect(await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.invalidFeedSignature)
        #expect(store.load().lastCheckFailed)
    }

    @Test("an http feed URL is refused without a request")
    func httpFeedURLRefusedWithoutRequest() async throws {
        var cfg = try controller().configuration
        cfg.feedURL = URL(string: "http://updates.example.org/appcast.json")!
        let c = UpdateController(configuration: cfg, store: store, transport: net, fileSystem: LiveFileSystem(), clock: clock)
        #expect(await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.insecureURL("http://updates.example.org/appcast.json"))
        #expect(net.requests.isEmpty)
    }

    @Test("a redirect to http is refused")
    func redirectToHTTPRefused() async throws {
        net.on(feedURL, .redirect(to: URL(string: "http://updates.example.org/appcast.json")!))
        net.on(URL(string: "http://updates.example.org/appcast.json")!, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key)))
        let c = try controller()
        #expect(
            await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.insecureURL("http://updates.example.org/appcast.json"),
            "must not follow")
    }

    @Test("a redirect to another host is refused")
    func redirectToOtherHostRefused() async throws {
        net.on(feedURL, .redirect(to: URL(string: "https://evil.example.net/appcast.json")!))
        net.on(URL(string: "https://evil.example.net/appcast.json")!, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key)))
        let c = try controller()
        #expect(await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.disallowedHost("evil.example.net"))
    }

    @Test("an HTTP error status is reported")
    func httpErrorStatus() async throws {
        net.set(feedURL, .response(status: 500))
        let c = try controller()
        #expect(await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.httpStatus(500))
    }

    @Test("an oversize feed is refused")
    func oversizeFeedRefused() async throws {
        net.set(feedURL, .response(status: 200, body: Data(repeating: 65, count: 5000)))
        var l = NetworkLimits()
        l.maxFeedBytes = 1000
        let c = try controller(limits: l)
        #expect(await thrown { try await c.checkForUpdate() } as? UpdateError == UpdateError.feedTooLarge(1000))
    }

    @Test("an older or equal build is up to date")
    func olderOrEqualBuildIsUpToDate() async throws {
        serveFeed([Fixture.item(version: "0.9", build: 9), Fixture.item(version: "1.0", build: 10)])
        let r = try await controller().checkForUpdate()
        #expect(r == .upToDate)
    }

    @Test("a stale replayed feed is refused")
    func staleReplayedFeedRefused() async throws {
        serveFeed([Fixture.item()], date: Date(timeIntervalSince1970: 1_800_000_000))
        _ = try await controller().checkForUpdate()
        serveFeed([Fixture.item(version: "1.5", build: 15)], date: Date(timeIntervalSince1970: 1_700_000_000))
        let c = try controller()
        #expect(await thrown { try await c.checkForUpdate(force: true) } as? UpdateError == UpdateError.staleFeed)
    }

    @Test("the interval and force decide when a check runs")
    func intervalAndForce() async throws {
        serveFeed([Fixture.item()])
        let c = try controller()
        _ = try await c.checkForUpdate()
        clock.advance(by: 3600)
        let r1 = try await c.checkForUpdate()
        #expect(r1 == .notDue)
        clock.advance(by: 25 * 3600)
        let r2 = try await c.checkForUpdate()
        if case .available = r2 {} else { Issue.record("\(r2)") }
        let before = net.requests.count
        let r3 = try await c.checkForUpdate(force: true)
        if case .available = r3 {} else { Issue.record("\(r3)") }
        #expect(net.requests.count == before + 1)
    }

    @Test("a beta item is offered only on the beta channel")
    func channels() async throws {
        let beta = Fixture.item(version: "2.1-beta.1", build: 21, channel: .beta)
        serveFeed([beta])
        let c = try controller()
        let r1 = try await c.checkForUpdate(force: true)
        #expect(r1 == .upToDate)
        var p = store.load()
        p.channel = .beta
        store.save(p)
        let r2 = try await c.checkForUpdate(force: true)
        #expect(r2 == .available(beta))
    }

    @Test("a skipped version is not offered unless forced")
    func skippedVersion() async throws {
        let item = Fixture.item()
        serveFeed([item])
        let c = try controller()
        try c.skip(item.version)
        let r1 = try await c.checkForUpdate()
        #expect(r1 == .upToDate)
        let r2 = try await c.checkForUpdate(force: true)
        #expect(r2 == .available(item))
    }

    /// Installing looks the offer up again without the skipped list, so an older release offered here could never be installed.
    @Test("skipping the newest release does not offer an older one in its place")
    func skippingTheNewestReleaseOffersNoOlderOne() async throws {
        let older = Fixture.item(version: "1.5", build: 15)
        serveFeed([older, Fixture.item()])
        let c = try controller()
        try c.skip(Version("2.0")!)
        #expect(try await c.checkForUpdate() == .upToDate)
        #expect(try await c.checkForUpdate(force: true) == .available(Fixture.item()))
    }

    @Test("an item needing a newer macOS is filtered out")
    func minimumOSFiltered() async throws {
        serveFeed([Fixture.item(minOS: "16.0")])
        let r = try await controller(os: "15.4").checkForUpdate()
        #expect(r == .upToDate)
    }
}
