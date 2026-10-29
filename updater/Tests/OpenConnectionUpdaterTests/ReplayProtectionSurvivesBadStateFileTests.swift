import XCTest
import CryptoKit
import FileSystemPort
import PortsTestSupport
@testable import OpenConnectionUpdater

/// BUG-UPD-03: the newest accepted feed date is never reset by a state file that cannot be read or written.
final class ReplayProtectionSurvivesBadStateFileTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    let feedURL = URL(string: "https://updates.example.org/appcast.json")!
    let newer = Date(timeIntervalSince1970: 1_800_000_000)
    let older = Date(timeIntervalSince1970: 1_700_000_000)
    var root: URL!
    var running: URL!
    var net = ScriptedHTTPTransport()
    let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_100))
    var stateDir: URL { root.appendingPathComponent("Updates") }
    var stateFile: URL { stateDir.appendingPathComponent("updates.json") }

    override func setUp() {
        root = Fixture.tempDir()
        let apps = root.appendingPathComponent("Applications")
        try! FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        running = Fixture.makeApp(in: apps, version: "1.0", build: 10)
    }
    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateFile.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// A fresh store and controller each time, as after a relaunch.
    func controller() -> UpdateController {
        let cfg = UpdaterConfiguration(
            feedURL: feedURL, publicKey: PinnedKey(key.publicKey), allowedHosts: ["updates.example.org"],
            runningApp: running, currentVersion: Version("1.0")!, currentBuild: 10, operatingSystem: Version("15.4")!,
            stagingRoot: root.appendingPathComponent("staging"), backupDirectory: root.appendingPathComponent("backup"))
        return UpdateController(
            configuration: cfg, store: FilePreferencesStore(url: stateFile, fileSystem: LiveFileSystem()), transport: net,
            verifier: FakeVerifier(), fileSystem: LiveFileSystem(), clock: clock)
    }
    func serveFeed(date: Date, build: Int = 20) {
        let version = build == 20 ? "2.0" : "1.\(build - 10)"
        net.set(feedURL, .response(status: 200, body: Fixture.feedData([Fixture.item(version: version, build: build)], key: key, date: date)))
    }
    func acceptNewerFeed() async throws {
        serveFeed(date: newer)
        _ = try await controller().checkForUpdate(force: true)
        XCTAssertEqual(try FilePreferencesStore(url: stateFile, fileSystem: LiveFileSystem()).loadOrThrow().newestFeedDate, newer)
    }

    func testReplayedOlderFeedRefusedAfterRelaunch() async throws {
        try await acceptNewerFeed()
        serveFeed(date: older, build: 15)
        do {
            _ = try await controller().checkForUpdate(force: true)
            XCTFail("older feed accepted")
        } catch { XCTAssertEqual(error as? UpdateError, .staleFeed) }
    }

    func testCorruptStateFileRefusesCheckInsteadOfAcceptingOlderFeed() async throws {
        try await acceptNewerFeed()
        try Data("{\"newestFeedDate\": tru".utf8).write(to: stateFile)  // truncated
        net = ScriptedHTTPTransport()
        serveFeed(date: older, build: 15)
        do {
            _ = try await controller().checkForUpdate(force: true)
            XCTFail("older feed accepted")
        } catch { guard case .preferencesUnreadable = error as? UpdateError else { return XCTFail("\(error)") } }
        XCTAssertTrue(net.requests.isEmpty, "no feed is fetched while the state is unknown")
    }

    func testUnreadableStateFileRefusesCheck() async throws {
        try await acceptNewerFeed()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stateFile.path)
        serveFeed(date: older, build: 15)
        do {
            _ = try await controller().checkForUpdate(force: true)
            XCTFail("older feed accepted")
        } catch { guard case .preferencesUnreadable = error as? UpdateError else { return XCTFail("\(error)") } }
    }

    func testUnreadableStateFileIsNeverOverwrittenWithDefaults() async throws {
        let garbage = Data("not json".utf8)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try garbage.write(to: stateFile)
        let c = controller()
        serveFeed(date: older, build: 15)
        _ = try? await c.checkForUpdate(force: true)
        c.skip(Version("1.5")!)
        FilePreferencesStore(url: stateFile, fileSystem: LiveFileSystem()).save(UpdatePreferences())
        XCTAssertEqual(try Data(contentsOf: stateFile), garbage)
    }

    func testFeedDateThatCannotBeSavedIsNotOffered() async throws {
        try await acceptNewerFeed()
        let saved = try Data(contentsOf: stateFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stateDir.path)  // atomic write cannot create its temp file
        serveFeed(date: newer.addingTimeInterval(60), build: 30)
        do {
            _ = try await controller().checkForUpdate(force: true)
            XCTFail("offer returned without saving the feed date")
        } catch { guard case .preferencesUnwritable = error as? UpdateError else { return XCTFail("\(error)") } }
        XCTAssertEqual(try Data(contentsOf: stateFile), saved)
    }

    func testMissingStateFileIsAFirstRun() async throws {
        serveFeed(date: older, build: 15)
        let r = try await controller().checkForUpdate(force: true)
        guard case .available = r else { return XCTFail("\(r)") }
        XCTAssertEqual(try FilePreferencesStore(url: stateFile, fileSystem: LiveFileSystem()).loadOrThrow().newestFeedDate, older)
    }
}
