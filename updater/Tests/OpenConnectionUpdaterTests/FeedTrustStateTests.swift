import Clocks
import CryptoKit
import FileSystemPort
import PortsTestSupport
import XCTest

@testable import OpenConnectionUpdater

/// SRP-UPD-02: the newest accepted feed date is its own state with one owner (the update controller), apart from the user's
/// preferences, which the app also writes. Both still live in the one `updates.json`, in the format it always had.
final class FeedTrustStateTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/state/Updates/updates.json")
    private let fileSystem = InMemoryFileSystem()
    private let newer = Date(timeIntervalSince1970: 1_800_000_000)
    private let older = Date(timeIntervalSince1970: 1_700_000_000)

    private func store() -> FilePreferencesStore { FilePreferencesStore(url: file, fileSystem: fileSystem) }
    private func rawKeys() throws -> Set<String> {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: fileSystem.read(file)) as? [String: Any])
        return Set(object.keys)
    }

    func testAFileWrittenBeforeTheSplitStillCarriesTheReplayDate() throws {
        fileSystem.seed(file, try GoldenFile.read("UpdatePreferences", "updates.json"))
        XCTAssertEqual(try store().loadTrust().newestFeedDate, Date(timeIntervalSince1970: 1_799_990_000), "read from the old file, nothing migrated")
        XCTAssertEqual(try store().loadOrThrow().channel, .beta, "the same file still holds the preferences")
    }

    func testResettingThePreferencesKeepsTheTrustState() throws {
        try store().saveTrust(FeedTrustState(newestFeedDate: newer))
        var changed = UpdatePreferences()
        changed.channel = .beta
        try store().saveOrThrow(changed)
        store().save(UpdatePreferences())
        XCTAssertEqual(try store().loadTrust().newestFeedDate, newer)
        store().update { $0 = UpdatePreferences() }
        XCTAssertEqual(try store().loadTrust().newestFeedDate, newer)
        XCTAssertEqual(try store().loadOrThrow(), UpdatePreferences())
        XCTAssertTrue(try rawKeys().contains("newestFeedDate"), "the date is still in the file under its old key")
    }

    func testSavingTheTrustStateKeepsThePreferences() throws {
        var chosen = UpdatePreferences()
        chosen.channel = .beta
        chosen.skippedVersions = [Version("1.5")!]
        store().save(chosen)
        try store().saveTrust(FeedTrustState(newestFeedDate: newer))
        XCTAssertEqual(try store().loadOrThrow(), chosen)
    }

    func testAFileWithoutTheReplayDateIsAFirstRunForTheTrustState() throws {
        store().save(UpdatePreferences())
        XCTAssertNil(try store().loadTrust().newestFeedDate)
        XCTAssertFalse(try rawKeys().contains("newestFeedDate"))
        XCTAssertFalse(FeedTrustState().isReplay(older))
    }

    func testAFeedOlderThanTheNewestAcceptedOneIsAReplay() {
        let trust = FeedTrustState(newestFeedDate: newer)
        XCTAssertTrue(trust.isReplay(older))
        XCTAssertFalse(trust.isReplay(newer), "the same feed again is not a replay")
        XCTAssertFalse(trust.isReplay(newer.addingTimeInterval(1)))
    }

    func testConcurrentUpdatesAreNotLost() throws {
        let store = store()
        let versions = (1...40).map { Version("1.\($0)")! }
        DispatchQueue.concurrentPerform(iterations: versions.count) { index in
            store.update { $0.skippedVersions.append(versions[index]) }
        }
        XCTAssertEqual(Set(try store.loadOrThrow().skippedVersions.map(\.description)), Set(versions.map(\.description)))
    }

    func testTheInMemoryStoreKeepsThePreferencesAndTheTrustStateApart() throws {
        let memory = InMemoryPreferencesStore()
        try memory.saveTrust(FeedTrustState(newestFeedDate: newer))
        memory.save(UpdatePreferences())
        memory.update { $0.channel = .beta }
        XCTAssertEqual(try memory.loadTrust().newestFeedDate, newer)
        XCTAssertEqual(try memory.updateOrThrow { $0.automaticChecks = false }.channel, .beta)
        XCTAssertFalse(memory.load().automaticChecks)
    }
}

/// SRP-UPD-02 at the controller: the check changes only its own fields, whatever the app wrote meanwhile.
final class UpdateCheckKeepsSettingsChangesTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private let feedURL = URL(string: "https://updates.example.org/appcast.json")!
    private let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_100))
    private let net = ScriptedHTTPTransport()
    private let fileSystem = InMemoryFileSystem()
    private let file = URL(fileURLWithPath: "/state/Updates/updates.json")
    private var root: URL!
    private var running: URL!

    override func setUp() {
        root = Fixture.tempDir()
        running = Fixture.makeApp(in: root, version: "1.0", build: 10)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func controller(store: FilePreferencesStore) -> UpdateController {
        let configuration = UpdaterConfiguration(
            feedURL: feedURL, publicKey: PinnedKey(key.publicKey), allowedHosts: ["updates.example.org"], runningApp: running,
            currentVersion: Version("1.0")!, currentBuild: 10, operatingSystem: Version("15.4")!,
            stagingRoot: root.appendingPathComponent("staging"), backupDirectory: root.appendingPathComponent("backup"))
        return UpdateController(
            configuration: configuration, store: store, transport: net, verifier: FakeVerifier(), fileSystem: LiveFileSystem(), clock: clock)
    }
    private func serve(date: Date) {
        net.set(feedURL, .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key, date: date)))
    }

    /// The app changes the channel while the check is on the network: with a load-then-save of the whole preferences the check's save
    /// would have put the old channel back.
    func testASettingsChangeDuringACheckSurvivesTheCheck() async throws {
        let store = FilePreferencesStore(url: file, fileSystem: fileSystem)
        net.respond { [key] _ in
            store.update {
                $0.channel = .beta
                $0.skippedVersions = [Version("1.5")!]
            }
            return .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key, date: Date(timeIntervalSince1970: 1_800_000_000)))
        }
        _ = try await controller(store: store).checkForUpdate(force: true)
        let stored = try store.loadOrThrow()
        XCTAssertEqual(stored.channel, .beta)
        XCTAssertEqual(stored.skippedVersions, [Version("1.5")!])
        XCTAssertEqual(stored.lastCheck, clock.now(), "and the check recorded its own result")
        XCTAssertEqual(try store.loadTrust().newestFeedDate, Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testTheCheckOwnsTheTrustStateAndAnOlderFeedIsStillRefusedAfterThePreferencesWereReset() async throws {
        let store = FilePreferencesStore(url: file, fileSystem: fileSystem)
        serve(date: Date(timeIntervalSince1970: 1_800_000_000))
        _ = try await controller(store: store).checkForUpdate(force: true)
        store.save(UpdatePreferences())  // "reset the update settings"
        serve(date: Date(timeIntervalSince1970: 1_700_000_000))
        do {
            _ = try await controller(store: store).checkForUpdate(force: true)
            XCTFail("an older feed was accepted after the preferences were reset")
        } catch { XCTAssertEqual(error as? UpdateError, .staleFeed) }
    }

    func testAnOlderFeedIsRefusedAgainstTheDateOfAFileWrittenBeforeTheSplit() async throws {
        fileSystem.seed(file, try GoldenFile.read("UpdatePreferences", "updates.json"))  // newest accepted feed: 1_799_990_000
        let store = FilePreferencesStore(url: file, fileSystem: fileSystem)
        serve(date: Date(timeIntervalSince1970: 1_799_000_000))
        do {
            _ = try await controller(store: store).checkForUpdate(force: true)
            XCTFail("a replayed feed was accepted")
        } catch { XCTAssertEqual(error as? UpdateError, .staleFeed) }
        serve(date: Date(timeIntervalSince1970: 1_800_000_000))
        _ = try await controller(store: store).checkForUpdate(force: true)
        XCTAssertEqual(try store.loadTrust().newestFeedDate, Date(timeIntervalSince1970: 1_800_000_000))
    }
}
