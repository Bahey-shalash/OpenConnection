import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// What the check does with the state file: BUG-UPD-03 (the newest accepted feed date is never reset by a state file that cannot be read
/// or written) and SRP-UPD-02 (the check changes only its own fields, whatever the app wrote meanwhile).
extension UpdateControllerTests {
    private var stateDir: URL { root.appendingPathComponent("Updates") }
    private var stateFile: URL { stateDir.appendingPathComponent("updates.json") }
    private static let newer = Date(timeIntervalSince1970: 1_800_000_000)
    private static let older = Date(timeIntervalSince1970: 1_700_000_000)

    private func fileStore() -> FilePreferencesStore { FilePreferencesStore(url: stateFile, fileSystem: LiveFileSystem()) }

    /// A fresh store and controller each time, as after a relaunch.
    private func relaunchedController() throws -> UpdateController { try controller(store: fileStore()) }

    private func serveFeed(date: Date, build: Int = 20) {
        let version = build == 20 ? "2.0" : "1.\(build - 10)"
        net.set(feedURL, .response(status: 200, body: Fixture.feedData([Fixture.item(version: version, build: build)], key: key, date: date)))
    }

    private func acceptNewerFeed() async throws {
        serveFeed(date: Self.newer)
        _ = try await relaunchedController().checkForUpdate(force: true)
        #expect(try fileStore().loadTrust().newestFeedDate == Self.newer)
    }

    /// Puts the state file's permissions back so the scratch folder can be removed.
    private func restorePermissions() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateFile.path)
    }

    @Test("a replayed older feed is refused after a relaunch")
    func replayedOlderFeedRefusedAfterRelaunch() async throws {
        try await acceptNewerFeed()
        serveFeed(date: Self.older, build: 15)
        let c = try relaunchedController()
        #expect(await thrown { try await c.checkForUpdate(force: true) } as? UpdateError == UpdateError.staleFeed, "older feed accepted")
    }

    @Test("a corrupt state file refuses the check instead of accepting an older feed")
    func corruptStateFileRefusesCheckInsteadOfAcceptingOlderFeed() async throws {
        try await acceptNewerFeed()
        try Data("{\"newestFeedDate\": tru".utf8).write(to: stateFile)  // truncated
        let before = net.requests.count
        serveFeed(date: Self.older, build: 15)
        let c = try relaunchedController()
        let error = await thrown { try await c.checkForUpdate(force: true) } as? UpdateError
        #expect(error?.isPreferencesUnreadable == true, "\(String(describing: error))")
        #expect(net.requests.count == before, "no feed is fetched while the state is unknown")
    }

    @Test("an unreadable state file refuses the check")
    func unreadableStateFileRefusesCheck() async throws {
        defer { restorePermissions() }
        try await acceptNewerFeed()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: stateFile.path)
        serveFeed(date: Self.older, build: 15)
        let c = try relaunchedController()
        let error = await thrown { try await c.checkForUpdate(force: true) } as? UpdateError
        #expect(error?.isPreferencesUnreadable == true, "\(String(describing: error))")
    }

    @Test("an unreadable state file is never overwritten with defaults")
    func unreadableStateFileIsNeverOverwrittenWithDefaults() async throws {
        let garbage = Data("not json".utf8)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try garbage.write(to: stateFile)
        let c = try relaunchedController()
        serveFeed(date: Self.older, build: 15)
        _ = try? await c.checkForUpdate(force: true)
        #expect(throws: UpdateError.self) { try c.skip(Version("1.5")!) }
        fileStore().save(UpdatePreferences())
        #expect(try Data(contentsOf: stateFile) == garbage)
    }

    @Test("a feed date that cannot be saved is not offered")
    func feedDateThatCannotBeSavedIsNotOffered() async throws {
        defer { restorePermissions() }
        try await acceptNewerFeed()
        let saved = try Data(contentsOf: stateFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: stateDir.path)  // atomic write cannot create its temp file
        serveFeed(date: Self.newer.addingTimeInterval(60), build: 30)
        let c = try relaunchedController()
        let error = await thrown { try await c.checkForUpdate(force: true) } as? UpdateError
        #expect(error?.isPreferencesUnwritable == true, "\(String(describing: error))")
        #expect(try Data(contentsOf: stateFile) == saved)
    }

    @Test("a missing state file is a first run")
    func missingStateFileIsAFirstRun() async throws {
        serveFeed(date: Self.older, build: 15)
        let r = try await relaunchedController().checkForUpdate(force: true)
        if case .available = r {} else { Issue.record("\(r)") }
        #expect(try fileStore().loadTrust().newestFeedDate == Self.older)
    }

    /// The app changes the channel while the check is on the network: with a load-then-save of the whole preferences the check's save
    /// would have put the old channel back.
    @Test("a settings change during a check survives the check")
    func settingsChangeDuringACheckSurvivesTheCheck() async throws {
        let store = FilePreferencesStore(url: URL(fileURLWithPath: "/state/Updates/updates.json"), fileSystem: InMemoryFileSystem())
        net.respond { [key] _ in
            store.update {
                $0.channel = .beta
                $0.skippedVersions = [Version("1.5")!]
            }
            return .response(status: 200, body: Fixture.feedData([Fixture.item()], key: key, date: Date(timeIntervalSince1970: 1_800_000_000)))
        }
        _ = try await controller(store: store).checkForUpdate(force: true)
        let stored = try store.loadOrThrow()
        #expect(stored.channel == .beta)
        #expect(stored.skippedVersions == [Version("1.5")!])
        #expect(stored.lastCheck == clock.now(), "and the check recorded its own result")
        #expect(try store.loadTrust().newestFeedDate == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test("the check owns the trust state, so an older feed is still refused after the preferences were reset")
    func checkOwnsTheTrustStateAndAnOlderFeedIsStillRefusedAfterThePreferencesWereReset() async throws {
        let store = FilePreferencesStore(url: URL(fileURLWithPath: "/state/Updates/updates.json"), fileSystem: InMemoryFileSystem())
        serveFeed(date: Self.newer, build: 20)
        _ = try await controller(store: store).checkForUpdate(force: true)
        store.save(UpdatePreferences())  // "reset the update settings"
        serveFeed(date: Self.older, build: 20)
        let c = try controller(store: store)
        #expect(
            await thrown { try await c.checkForUpdate(force: true) } as? UpdateError == UpdateError.staleFeed,
            "an older feed was accepted after the preferences were reset")
    }

    @Test("an older feed is refused against the date of a file written before the split")
    func olderFeedIsRefusedAgainstTheDateOfAFileWrittenBeforeTheSplit() async throws {
        let fileSystem = InMemoryFileSystem()
        let file = URL(fileURLWithPath: "/state/Updates/updates.json")
        fileSystem.seed(file, try GoldenFile.read("UpdatePreferences", "updates.json"))  // newest accepted feed: 1_799_990_000
        let store = FilePreferencesStore(url: file, fileSystem: fileSystem)
        serveFeed(date: Date(timeIntervalSince1970: 1_799_000_000), build: 20)
        let c = try controller(store: store)
        #expect(await thrown { try await c.checkForUpdate(force: true) } as? UpdateError == UpdateError.staleFeed, "a replayed feed was accepted")
        serveFeed(date: Self.newer, build: 20)
        _ = try await controller(store: store).checkForUpdate(force: true)
        #expect(try store.loadTrust().newestFeedDate == Self.newer)
    }
}
