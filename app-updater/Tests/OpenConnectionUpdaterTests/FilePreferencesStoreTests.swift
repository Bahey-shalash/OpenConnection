import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// SRP-UPD-02 and DIP-UPD-03: the preferences store on the in-memory file system, where a failing disk can be scripted. Preferences and the
/// feed trust state both live in the one `updates.json`, in the format it always had.
struct FilePreferencesStoreTests {
    private let directory = URL(fileURLWithPath: "/state/Updates")
    private var file: URL { directory.appendingPathComponent("updates.json") }
    private let fileSystem = InMemoryFileSystem()
    private let scratch = ScratchFolder("updater-prefs")
    private let newer = Date(timeIntervalSince1970: 1_800_000_000)

    private func store() -> FilePreferencesStore { FilePreferencesStore(url: file, fileSystem: fileSystem) }
    private func dated(_ seconds: TimeInterval) -> FeedTrustState { FeedTrustState(newestFeedDate: Date(timeIntervalSince1970: seconds)) }
    private func rawKeys() throws -> Set<String> {
        let object = try #require(JSONSerialization.jsonObject(with: fileSystem.read(file)) as? [String: Any])
        return Set(object.keys)
    }

    @Test("a file written before the split still carries the replay date")
    func fileWrittenBeforeTheSplitStillCarriesTheReplayDate() throws {
        fileSystem.seed(file, try GoldenFile.read("UpdatePreferences", "updates.json"))
        #expect(try store().loadTrust().newestFeedDate == Date(timeIntervalSince1970: 1_799_990_000), "read from the old file, nothing migrated")
        #expect(try store().loadOrThrow().channel == .beta, "the same file still holds the preferences")
    }

    @Test("resetting the preferences keeps the trust state")
    func resettingThePreferencesKeepsTheTrustState() throws {
        try store().saveTrust(FeedTrustState(newestFeedDate: newer))
        var changed = UpdatePreferences()
        changed.channel = .beta
        try store().saveOrThrow(changed)
        store().save(UpdatePreferences())
        #expect(try store().loadTrust().newestFeedDate == newer)
        store().update { $0 = UpdatePreferences() }
        #expect(try store().loadTrust().newestFeedDate == newer)
        #expect(try store().loadOrThrow() == UpdatePreferences())
        #expect(try rawKeys().contains("newestFeedDate"), "the date is still in the file under its old key")
    }

    @Test("saving the trust state keeps the preferences")
    func savingTheTrustStateKeepsThePreferences() throws {
        var chosen = UpdatePreferences()
        chosen.channel = .beta
        chosen.skippedVersions = [Version("1.5")!]
        store().save(chosen)
        try store().saveTrust(FeedTrustState(newestFeedDate: newer))
        #expect(try store().loadOrThrow() == chosen)
    }

    @Test("a file without the replay date is a first run for the trust state")
    func fileWithoutTheReplayDateIsAFirstRunForTheTrustState() throws {
        store().save(UpdatePreferences())
        #expect(try store().loadTrust().newestFeedDate == nil)
        #expect(try !rawKeys().contains("newestFeedDate"))
    }

    @Test("concurrent updates are not lost")
    func concurrentUpdatesAreNotLost() throws {
        let store = store()
        let versions = (1...40).map { Version("1.\($0)")! }
        DispatchQueue.concurrentPerform(iterations: versions.count) { index in
            store.update { $0.skippedVersions.append(versions[index]) }
        }
        #expect(Set(try store.loadOrThrow().skippedVersions.map(\.description)) == Set(versions.map(\.description)))
    }

    @Test("a save creates the folder and round-trips")
    func saveCreatesTheFolderAndRoundTrips() throws {
        try store().saveTrust(dated(1_800_000_000))
        #expect(try store().loadTrust().newestFeedDate == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try fileSystem.attributes(file).mode == 0o644)
    }

    @Test("a write that tears leaves the old state and is reported")
    func writeThatTearsLeavesTheOldStateAndIsReported() throws {
        try store().saveTrust(dated(1_800_000_000))
        fileSystem.tearNextReplace()
        let error = #expect(throws: UpdateError.self) { try store().saveTrust(dated(1_800_001_000)) }
        #expect(error?.isPreferencesUnwritable == true, "\(String(describing: error))")
        #expect(try store().loadTrust().newestFeedDate == Date(timeIntervalSince1970: 1_800_000_000))
    }

    @Test("a failing folder creation is reported as unwritable")
    func failingFolderCreationIsReportedAsUnwritable() {
        fileSystem.failNext(.createDirectory, with: .permissionDenied(directory.path))
        let error = #expect(throws: UpdateError.self) { try store().saveTrust(dated(1)) }
        #expect(error?.isPreferencesUnwritable == true, "\(String(describing: error))")
    }

    @Test("an unreadable file refuses the check and is never overwritten by best-effort saves")
    func unreadableFileRefusesTheCheckAndIsNeverOverwrittenByBestEffortSaves() throws {
        try store().saveTrust(dated(1_800_000_000))
        let before = try fileSystem.read(file)
        fileSystem.failNext(.read, at: file, with: .permissionDenied(file.path))
        let error = #expect(throws: UpdateError.self) { try store().loadOrThrow() }
        #expect(error?.isPreferencesUnreadable == true, "\(String(describing: error))")
        fileSystem.failNext(.read, at: file, with: .io("disk error", code: 5))
        store().save(UpdatePreferences())
        #expect(try fileSystem.read(file) == before)
    }

    @Test("a corrupt file is unreadable, not defaults")
    func corruptFileIsUnreadableNotDefaults() throws {
        fileSystem.seed(file, Data("{\"newestFeedDate\": tru".utf8))
        let error = #expect(throws: UpdateError.self) { try store().loadOrThrow() }
        #expect(error?.isPreferencesUnreadable == true, "\(String(describing: error))")
        store().save(UpdatePreferences())
        #expect(try fileSystem.read(file) == Data("{\"newestFeedDate\": tru".utf8))
        #expect(store().load() == UpdatePreferences(), "display falls back to defaults")
    }

    @Test("a missing file is a first run")
    func missingFileIsAFirstRun() throws { #expect(try store().loadOrThrow() == UpdatePreferences()) }

    @Test("preferences round-trip through a real file")
    func roundTripThroughARealFile() throws {
        let f = FilePreferencesStore(url: try scratch.directory().appendingPathComponent("p/prefs.json"), fileSystem: LiveFileSystem())
        var p = UpdatePreferences()
        p.channel = .beta
        p.skippedVersions = [Version("1.2")!]
        p.lastCheck = Date(timeIntervalSince1970: 1_800_000_000)
        f.save(p)
        #expect(f.load() == p)
    }
}
