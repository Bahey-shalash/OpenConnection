import XCTest
import CryptoKit
import Clocks
import FileSystemPort
import HTTPTransport
import PortsTestSupport
@testable import OpenConnectionUpdater

final class UpdateControllerTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    let feedURL = URL(string: "https://updates.example.org/appcast.json")!
    var root: URL!
    var installDir: URL!
    var running: URL!
    var store: InMemoryPreferencesStore!
    let net = ScriptedHTTPTransport()
    let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_100))

    override func setUp() {
        root = Fixture.tempDir()
        installDir = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: installDir, withIntermediateDirectories: true)
        running = Fixture.makeApp(in: installDir, version: "1.0", build: 10, marker: "old")
        store = InMemoryPreferencesStore()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func controller(
        verifier: BundleVerifier = FakeVerifier(), unarchiver: Unarchiver? = nil, fileSystem: any FileSystem = LiveFileSystem(),
        limits: NetworkLimits = NetworkLimits(), os: String = "15.4"
    ) -> UpdateController {
        var cfg = UpdaterConfiguration(
            feedURL: feedURL, publicKey: PinnedKey(key.publicKey), allowedHosts: ["updates.example.org"],
            runningApp: running, currentVersion: Version("1.0")!, currentBuild: 10, operatingSystem: Version(os)!,
            stagingRoot: root.appendingPathComponent("staging"), backupDirectory: root.appendingPathComponent("backup"))
        cfg.limits = limits
        return UpdateController(
            configuration: cfg, store: store, transport: net, verifier: verifier,
            unarchiver: unarchiver ?? FakeUnarchiver(source: newApp()), fileSystem: fileSystem, clock: clock)
    }
    func newApp(version: String = "2.0", build: Int = 20, id: String = "org.example.openconnection") -> URL {
        let dir = root.appendingPathComponent("built-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Fixture.makeApp(in: dir, id: id, version: version, build: build, marker: "new")
    }
    func serveFeed(_ items: [AppcastItem], date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        net.set(feedURL, .response(status: 200, body: Fixture.feedData(items, key: key, date: date)))
    }
    func serveDownload(_ item: AppcastItem, body: Data = Data("payload".utf8)) {
        net.set(item.downloadURL, .response(status: 200, body: body))
    }

    // MARK: check

    func testAvailableUpdate() async throws {
        let item = Fixture.item()
        serveFeed([item])
        let r = try await controller().checkForUpdate()
        XCTAssertEqual(r, .available(item))
        XCTAssertNotNil(store.load().lastCheck)
    }

    func testInvalidFeedSignatureRefused() async {
        net.set(feedURL, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: Curve25519.Signing.PrivateKey())))
        do {
            _ = try await controller().checkForUpdate()
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .invalidFeedSignature) }
        XCTAssertTrue(store.load().lastCheckFailed)
    }

    func testHTTPFeedURLRefusedWithoutRequest() async {
        var cfg = controller().configuration
        cfg.feedURL = URL(string: "http://updates.example.org/appcast.json")!
        let c = UpdateController(configuration: cfg, store: store, transport: net, fileSystem: LiveFileSystem(), clock: clock)
        do {
            _ = try await c.checkForUpdate()
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .insecureURL("http://updates.example.org/appcast.json")) }
        XCTAssertTrue(net.requests.isEmpty)
    }

    func testRedirectToHTTPRefused() async {
        net.on(feedURL, .redirect(to: URL(string: "http://updates.example.org/appcast.json")!))
        net.on(URL(string: "http://updates.example.org/appcast.json")!, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key)))
        do {
            _ = try await controller().checkForUpdate()
            XCTFail("must not follow")
        } catch { XCTAssertEqual(error as? UpdateError, .insecureURL("http://updates.example.org/appcast.json")) }
    }

    func testRedirectToOtherHostRefused() async {
        net.on(feedURL, .redirect(to: URL(string: "https://evil.example.net/appcast.json")!))
        net.on(URL(string: "https://evil.example.net/appcast.json")!, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key)))
        do {
            _ = try await controller().checkForUpdate()
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .disallowedHost("evil.example.net")) }
    }

    func testHTTPErrorStatus() async {
        net.set(feedURL, .response(status: 500))
        do {
            _ = try await controller().checkForUpdate()
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .httpStatus(500)) }
    }

    func testOversizeFeedRefused() async {
        net.set(feedURL, .response(status: 200, body: Data(repeating: 65, count: 5000)))
        var l = NetworkLimits()
        l.maxFeedBytes = 1000
        do {
            _ = try await controller(limits: l).checkForUpdate()
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .feedTooLarge(1000)) }
    }

    func testOlderOrEqualBuildIsUpToDate() async throws {
        serveFeed([Fixture.item(version: "0.9", build: 9), Fixture.item(version: "1.0", build: 10)])
        let r = try await controller().checkForUpdate()
        XCTAssertEqual(r, .upToDate)
    }

    func testStaleReplayedFeedRefused() async throws {
        serveFeed([Fixture.item()], date: Date(timeIntervalSince1970: 1_800_000_000))
        _ = try await controller().checkForUpdate()
        serveFeed([Fixture.item(version: "1.5", build: 15)], date: Date(timeIntervalSince1970: 1_700_000_000))
        do {
            _ = try await controller().checkForUpdate(force: true)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .staleFeed) }
    }

    func testIntervalAndForce() async throws {
        serveFeed([Fixture.item()])
        let c = controller()
        _ = try await c.checkForUpdate()
        clock.advance(by: 3600)
        let r1 = try await c.checkForUpdate()
        XCTAssertEqual(r1, .notDue)
        clock.advance(by: 25 * 3600)
        let r2 = try await c.checkForUpdate()
        if case .available = r2 {} else { XCTFail() }
        let before = net.requests.count
        let r3 = try await c.checkForUpdate(force: true)
        if case .available = r3 {} else { XCTFail() }
        XCTAssertEqual(net.requests.count, before + 1)
    }

    func testFailedCheckRetriesSooner() async {
        var p = UpdatePreferences()
        p.lastCheck = clock.now()
        p.lastCheckFailed = true
        XCTAssertFalse(p.isCheckDue(now: clock.now().addingTimeInterval(600)))
        XCTAssertTrue(p.isCheckDue(now: clock.now().addingTimeInterval(3601)))
        p.lastCheckFailed = false
        XCTAssertFalse(p.isCheckDue(now: clock.now().addingTimeInterval(3601)))
        p.automaticChecks = false
        XCTAssertFalse(p.isCheckDue(now: clock.now().addingTimeInterval(1e9)))
    }

    func testChannels() async throws {
        let beta = Fixture.item(version: "2.1-beta.1", build: 21, channel: .beta)
        serveFeed([beta])
        let c = controller()
        let r1 = try await c.checkForUpdate(force: true)
        XCTAssertEqual(r1, .upToDate)
        var p = store.load()
        p.channel = .beta
        store.save(p)
        let r2 = try await c.checkForUpdate(force: true)
        XCTAssertEqual(r2, .available(beta))
    }

    func testSkippedVersion() async throws {
        let item = Fixture.item()
        serveFeed([item])
        let c = controller()
        c.skip(item.version)
        let r1 = try await c.checkForUpdate()
        XCTAssertEqual(r1, .upToDate)
        let r2 = try await c.checkForUpdate(force: true)
        XCTAssertEqual(r2, .available(item))
    }

    func testMinimumOSFiltered() async throws {
        serveFeed([Fixture.item(minOS: "16.0")])
        let r = try await controller(os: "15.4").checkForUpdate()
        XCTAssertEqual(r, .upToDate)
    }

    // MARK: stage

    func testStageSuccess() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let staged = try await controller().stage(item)
        XCTAssertEqual(try BundleInfo.read(from: staged.bundle).build, 20)
        XCTAssertEqual(Fixture.marker(staged.bundle), "new")
    }

    func testStageDowngradeRefused() async {
        let item = Fixture.item(version: "0.9", build: 9)
        serveDownload(item)
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .downgradeRefused(current: 10, offered: 9)) }
        XCTAssertFalse(net.requests.contains { $0.url == item.downloadURL })
    }

    func testBundleBuildLowerThanFeedClaimRefused() async {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(unarchiver: FakeUnarchiver(source: newApp(version: "0.5", build: 5)))
        do {
            _ = try await c.stage(item)
            XCTFail()
        } catch { guard case .bundleMismatch = error as! UpdateError else { return XCTFail() } }
    }

    func testHashMismatchRefused() async {
        let item = Fixture.item()
        serveDownload(item, body: Data("PAYLOAD".utf8))  // same size, different bytes
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .hashMismatch) }
        assertStagingEmpty()
    }

    func testOversizeRefused() async {
        let item = Fixture.item()
        serveDownload(item, body: Data(repeating: 1, count: 4096))
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .oversize(limit: 7)) }
        assertStagingEmpty()
    }

    func testGlobalDownloadCapRefused() async {
        let big = Data(repeating: 2, count: 2000)
        let item = Fixture.item(payload: big)
        serveDownload(item, body: big)
        var l = NetworkLimits()
        l.maxDownloadBytes = 1000
        do {
            _ = try await controller(limits: l).stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .oversize(limit: 1000)) }
    }

    func testTruncatedDownloadRefused() async {
        let item = Fixture.item()
        serveDownload(item, body: Data("pay".utf8))
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .sizeMismatch(expected: 7, actual: 3)) }
    }

    func testHTTPDownloadURLRefused() async {
        var item = Fixture.item()
        item.downloadURL = URL(string: "http://updates.example.org/x.zip")!
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .insecureURL("http://updates.example.org/x.zip")) }
        XCTAssertTrue(net.requests.isEmpty)
    }

    func testDownloadHostOutsideAllowListRefused() async {
        let item = Fixture.item(host: "cdn.evil.example")
        do {
            _ = try await controller().stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .disallowedHost("cdn.evil.example")) }
    }

    func testCodeSignatureInvalidRefused() async {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(verifier: FakeVerifier(error: .codeSignatureInvalid("a sealed resource is missing")))
        do {
            _ = try await c.stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .codeSignatureInvalid("a sealed resource is missing")) }
        assertStagingEmpty()
    }

    func testTeamIDMismatchRefused() async {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(verifier: FakeVerifier(error: .teamIDMismatch(expected: "AAAA", actual: "BBBB")))
        do {
            _ = try await c.stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .teamIDMismatch(expected: "AAAA", actual: "BBBB")) }
    }

    func testWrongBundleIdentifierRefused() async {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(unarchiver: FakeUnarchiver(source: newApp(id: "org.other.app")))
        do {
            _ = try await c.stage(item)
            XCTFail()
        } catch { guard case .bundleMismatch = error as! UpdateError else { return XCTFail() } }
    }

    func testNoAppInArchiveRefused() async {
        let item = Fixture.item()
        serveDownload(item)
        do {
            _ = try await controller(unarchiver: FakeUnarchiver(source: nil)).stage(item)
            XCTFail()
        } catch { XCTAssertEqual(error as? UpdateError, .noAppBundle) }
    }

    func assertStagingEmpty(file: StaticString = #filePath, line: UInt = #line) {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path)) ?? []
        XCTAssertTrue(items.isEmpty, "staging not cleaned: \(items)", file: file, line: line)
    }

    // MARK: install

    func testInstallReplacesAndKeepsPrevious() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller()
        let receipt = try c.install(try await c.stage(item))
        XCTAssertEqual(Fixture.marker(running), "new")
        XCTAssertEqual(receipt.previous.build, 10)
        XCTAssertEqual(Fixture.marker(receipt.backup), "old")
        assertStagingEmpty()
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: installDir.path)
        XCTAssertEqual(leftovers, ["OpenConnection.app"], "no temp siblings may remain")
    }

    func testRollbackWhenPostInstallVerificationFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(verifier: CountingVerifier(passes: 2))  // staging and the copy before the swap pass, installed copy fails
        let staged = try await c.stage(item)
        XCTAssertThrowsError(try c.install(staged)) { guard case .rolledBack = $0 as! UpdateError else { return XCTFail("\($0)") } }
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(try BundleInfo.read(from: running).build, 10)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installDir.path), ["OpenConnection.app"])
    }

    func testInstallRefusedOnTheCopyBeforeTheSwapLeavesTheAppUntouched() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(verifier: CountingVerifier(passes: 1))  // staging passes, the copy about to be swapped in fails
        let staged = try await c.stage(item)
        XCTAssertThrowsError(try c.install(staged)) { XCTAssertEqual($0 as? UpdateError, .codeSignatureInvalid("installed copy")) }
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installDir.path), ["OpenConnection.app"])
        assertStagingEmpty()
    }

    func testSwapUnsupportedFallsBackToRenames() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(fileSystem: FlakyFileSystem(failOn: [.swap]))
        let receipt = try c.install(try await c.stage(item))
        XCTAssertEqual(Fixture.marker(running), "new")
        XCTAssertEqual(Fixture.marker(receipt.backup), "old")
    }

    func testFallbackRollsBackWhenSecondRenameFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(fileSystem: FlakyFileSystem(failOn: [.swap], failMoves: [1]))  // move #0 target->backup ok, #1 sibling->target fails
        let staged = try await c.stage(item)
        XCTAssertThrowsError(try c.install(staged))
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installDir.path), ["OpenConnection.app"])
    }

    func testRollbackWhenRetiringOldCopyFails() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(fileSystem: FlakyFileSystem(failMoves: [0]))  // swap ok, then moving old into the backup folder fails
        let staged = try await c.stage(item)
        XCTAssertThrowsError(try c.install(staged)) { guard case .rolledBack = $0 as! UpdateError else { return XCTFail("\($0)") } }
        XCTAssertEqual(Fixture.marker(running), "old")
    }

    func testCopyFailureLeavesInstallUntouched() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller(fileSystem: FlakyFileSystem(failOn: [.copy]))
        let staged = try await c.stage(item)
        XCTAssertThrowsError(try c.install(staged))
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: installDir.path), ["OpenConnection.app"])
    }

    func testOnlyOnePreviousVersionKept() async throws {
        let c1 = controller()
        let i1 = Fixture.item()
        serveDownload(i1)
        _ = try c1.install(try await c1.stage(i1))
        // second update 2.0 -> 3.0
        var cfg = c1.configuration
        cfg.currentBuild = 20
        cfg.currentVersion = Version("2.0")!
        let c2 = UpdateController(
            configuration: cfg, store: store, transport: net, verifier: FakeVerifier(),
            unarchiver: FakeUnarchiver(source: newApp(version: "3.0", build: 30)))
        let i2 = Fixture.item(version: "3.0", build: 30)
        serveDownload(i2)
        _ = try c2.install(try await c2.stage(i2))
        let kept = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("backup").path)
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(kept[0].contains("2.0-20"), "\(kept)")
    }

    func testRollbackToPrevious() async throws {
        let item = Fixture.item()
        serveDownload(item)
        let c = controller()
        _ = try c.install(try await c.stage(item))
        let r = try c.rollbackToPrevious()
        XCTAssertEqual(Fixture.marker(running), "old")
        XCTAssertEqual(r.installed.build, 10)
        XCTAssertEqual(Fixture.marker(r.backup), "new")  // the bad version is now the kept one
    }

    func testRollbackWithoutBackupFails() {
        XCTAssertThrowsError(try controller().rollbackToPrevious()) { XCTAssertEqual($0 as? UpdateError, .noPreviousVersion) }
    }

    // MARK: real system pieces

    func testDittoUnpacksZip() throws {
        let src = Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: src) }
        Fixture.makeApp(in: src, version: "2.0", build: 20)
        let zip = src.appendingPathComponent("a.zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", src.appendingPathComponent("OpenConnection.app").path, zip.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: zip, into: out)
        XCTAssertEqual(try BundleInfo.read(from: BundleFinder.findApp(in: out, fileSystem: LiveFileSystem())).build, 20)
    }

    func testDittoRejectsGarbage() {
        let f = root.appendingPathComponent("bad.zip")
        try! Data("not a zip".utf8).write(to: f)
        XCTAssertThrowsError(try DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: f, into: root))
    }

    func testRealVerifierRefusesUnsignedBundle() {
        XCTAssertThrowsError(try SecurityBundleVerifier().verify(candidate: running, runningApp: running)) { error in
            guard let e = error as? UpdateError else { return XCTFail() }
            switch e {
            case .codeSignatureInvalid, .teamIDMismatch: break
            default: XCTFail("\(e)")
            }
        }
    }

    func testUpgradePlanOrdersExtensionBeforeDaemonBeforeRelaunch() {
        let order = UpgradePlan.steps.map(\.component)
        let ext = order.firstIndex(of: .systemExtension)!
        let daemon = order.lastIndex(of: .daemon)!
        let relaunch = order.lastIndex(of: .app)!
        XCTAssertLessThan(ext, daemon)
        XCTAssertLessThan(daemon, relaunch)
        XCTAssertEqual(UpgradePlan.steps.map(\.order), Array(1...UpgradePlan.steps.count))
    }

    func testFilePreferencesStoreRoundTrip() {
        let f = FilePreferencesStore(url: root.appendingPathComponent("p/prefs.json"), fileSystem: LiveFileSystem())
        var p = UpdatePreferences()
        p.channel = .beta
        p.skippedVersions = [Version("1.2")!]
        p.lastCheck = Date(timeIntervalSince1970: 1_800_000_000)
        f.save(p)
        XCTAssertEqual(f.load(), p)
    }
}
