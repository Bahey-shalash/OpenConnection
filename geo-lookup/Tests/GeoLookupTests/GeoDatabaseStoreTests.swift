import Clocks
import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import GeoLookup

/// DIP-GEO-01: the store's writes, swap, copies, listing and removals go through `FileSystem`, and the updater talks to a `GeoStoring`.
/// The in-memory file system makes each of them fail on its own; `install` never looks inside the files it moves, so plain bytes do.
struct GeoDatabaseStoreTests {
    let scratch = ScratchFolder("geo-store")

    private let directory = URL(fileURLWithPath: "/geo")

    private let files = InMemoryFileSystem()

    private func record(_ month: String) -> GeoInstallRecord {
        GeoInstallRecord(
            datasetMonth: month, sourceURL: "u", sourceSHA256: "s", fileSHA256: "f", installedAt: Date(timeIntervalSince1970: 1_790_000_000), ipv4Ranges: 1,
            ipv6Ranges: 1)
    }

    private func store() throws -> GeoDatabaseStore { try GeoDatabaseStore(directory: directory, clock: ManualClock(), fileSystem: files) }

    private func stage(_ store: GeoDatabaseStore, _ text: String) -> URL {
        let staged = store.stagingURL()
        files.seed(staged, Data(text.utf8))
        return staged
    }

    private func text(_ url: URL) throws -> String { String(decoding: try files.read(url), as: UTF8.self) }

    private func names() throws -> [String] { try files.list(directory).map(\.lastPathComponent) }

    @Test("a failed swap leaves the current database and the state as they were")
    func aFailedSwapLeavesTheCurrentDatabaseAndTheStateAsTheyWere() throws {
        let store = try store()
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.swap)
        #expect(throws: GeoError.downloadFailed("database could not be swapped in")) { try store.install(staged: staged, record: record("2026-10")) }
        #expect(try text(store.currentURL) == "A")
        #expect(try text(staged) == "B", "the staged file is still there for the updater to discard")
        #expect(!files.exists(store.previousURL))
        #expect(store.state().installed?.datasetMonth == "2026-09")
        #expect(store.state().previous == nil)
    }

    /// BUG-GEO-02 through the fake: the swap is the commit, so a state file that cannot be written does not make the install fail.
    @Test("a failed state write after the swap still installs and keeps the record in memory")
    func aFailedStateWriteAfterTheSwapStillInstallsAndKeepsTheRecordInMemory() throws {
        let store = try store()
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        files.failNext(.replace, at: store.stateURL)
        #expect(throws: Never.self) { try store.install(staged: stage(store, "B"), record: record("2026-10")) }
        #expect(try text(store.currentURL) == "B")
        #expect(try text(store.previousURL) == "A")
        #expect(store.state().installed?.datasetMonth == "2026-10")
        #expect(store.state().previous?.datasetMonth == "2026-09")
        try store.updateState { $0.lastAttemptAt = Date(timeIntervalSince1970: 1_790_100_000) }
        let onDisk = String(decoding: try files.read(store.stateURL), as: UTF8.self)
        #expect(onDisk.contains("2026-10") && onDisk.contains("lastAttemptAt"), "the record reaches the disk with the next update")
    }

    @Test("update state reports a failed state write")
    func aFailedStateWriteIsReportedByUpdateState() throws {
        let store = try store()
        files.failNext(.replace, at: store.stateURL)
        #expect(throws: (any Error).self) { try store.updateState { $0.lastFailure = "x" } }
        #expect(store.state().lastFailure == nil, "nothing was kept in memory for a write that was not an install")
    }

    /// Where the volume cannot swap, the install is a copy to the previous name and one rename: nothing is lost on the way.
    @Test("without an atomic swap the current database moves to previous and the staged one takes its place")
    func withoutAnAtomicSwapTheCurrentDatabaseMovesToPreviousAndTheStagedOneTakesItsPlace() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        try store.install(staged: stage(store, "B"), record: record("2026-10"))
        #expect(try text(store.currentURL) == "B")
        #expect(try text(store.previousURL) == "A")
        #expect(store.state().installed?.datasetMonth == "2026-10")
        #expect(store.state().previous?.datasetMonth == "2026-09")
        #expect(try names() == ["geo-state.json", "geoip.ocgeo", "geoip.ocgeo.previous"], "no staged or temporary file is left behind")
        #expect(try files.attributes(store.currentURL).mode == 0o600)
    }

    @Test("the fallback failing to copy changes nothing")
    func theFallbackFailingToCopyChangesNothing() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.copy)
        #expect(throws: (any Error).self) { try store.install(staged: staged, record: record("2026-10")) }
        #expect(try text(store.currentURL) == "A")
        #expect(!files.exists(store.previousURL))
        #expect(store.state().installed?.datasetMonth == "2026-09")
    }

    @Test("the fallback failing to rename the staged file leaves the current database in place")
    func theFallbackFailingToRenameTheStagedFileLeavesTheCurrentDatabaseInPlace() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.move, at: staged)
        #expect(throws: (any Error).self) { try store.install(staged: staged, record: record("2026-10")) }
        #expect(try text(store.currentURL) == "A")
        #expect(try text(store.previousURL) == "A", "at worst the previous database is a copy of the current one")
        #expect(store.state().installed?.datasetMonth == "2026-09")
        #expect(try !(names().contains { $0.hasPrefix(".previous-") }), "the temporary copy is gone")
    }

    @Test("a first install that cannot be renamed fails")
    func aFirstInstallThatCannotBeRenamedFails() throws {
        let store = try store()
        let staged = stage(store, "A")
        files.failNext(.move, at: staged)
        #expect(throws: GeoError.downloadFailed("database could not be installed")) { try store.install(staged: staged, record: record("2026-09")) }
        #expect(!files.exists(store.currentURL))
    }

    @Test("opening the store removes what a stopped update left behind")
    func openingTheStoreRemovesWhatAStoppedUpdateLeftBehind() throws {
        let first = try store()
        files.seed(first.currentURL, Data("A".utf8))
        files.seed(directory.appendingPathComponent(".incoming-1.tmp"), Data("half".utf8))
        files.seed(directory.appendingPathComponent(".geo-state.json.2.tmp"), Data("{".utf8))
        files.seed(directory.appendingPathComponent(".previous-3.tmp"), Data("A".utf8))
        _ = try store()
        #expect(try names() == ["geoip.ocgeo"])
    }

    @Test("a directory that cannot be listed still opens")
    func aDirectoryThatCannotBeListedStillOpens() throws {
        files.seed(directory.appendingPathComponent(".incoming-1.tmp"), Data("half".utf8))
        files.failNext(.list, at: directory)
        let store = try store()
        #expect(store.state() == GeoState())
        #expect(files.exists(directory.appendingPathComponent(".incoming-1.tmp")), "nothing is removed that could not be listed")
    }

    @Test("the seed install record is stamped with the injected clock")
    func theSeedInstallRecordIsStampedWithTheInjectedClock() throws {
        let dir = try scratch.directory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        try Fixture.build(Fixture.small).0.write(to: seed)
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_795_000_000))
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: clock)
        #expect(store.openCurrent() != nil)
        #expect(store.state().installed?.installedAt == clock.now())
    }

    /// The daemon is root and the seed lies in the app, which its owner may be able to write.
    @Test("a seed that is a link is refused, and the file it names is left alone")
    func aSeedThatIsALinkIsRefused() throws {
        let dir = try scratch.directory()
        let other = dir.appendingPathComponent("other.ocgeo")
        try Fixture.build(Fixture.small).0.write(to: other)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: other.path)
        let seed = dir.appendingPathComponent("seed.ocgeo")
        try FileManager.default.createSymbolicLink(at: seed, withDestinationURL: other)
        let logged = LockedBox<[String]>([])
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: ManualClock()) { logged.value.append($0) }
        #expect(store.openCurrent() == nil)
        #expect(!LiveFileSystem().exists(store.currentURL))
        #expect(try LiveFileSystem().attributes(other).mode == 0o644)
        #expect(logged.value.count == 1, "\(logged.value)")
    }

    @Test("the copy of the seed is a private file of its own")
    func theCopyOfTheSeedIsAPrivateFileOfItsOwn() throws {
        let dir = try scratch.directory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        let bytes = try Fixture.build(Fixture.small).0
        try bytes.write(to: seed)
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: ManualClock())
        let database = try #require(store.openCurrent())
        let copy = try LiveFileSystem().attributes(store.currentURL)
        #expect(copy.kind == .regular && copy.mode == 0o600)
        #expect(try Data(contentsOf: store.currentURL) == bytes)
        // What becomes of the seed afterwards does not reach the open database.
        let handle = try FileHandle(forWritingTo: seed)
        try handle.truncate(atOffset: 0)
        try handle.close()
        #expect(database.lookup("8.8.8.8") != nil)
    }

    @Test("a seed that cannot be copied still answers lookups")
    func aSeedThatCannotBeCopiedStillAnswersLookups() throws {
        let seed = try scratch.directory().appendingPathComponent("seed.ocgeo")
        try Fixture.build(Fixture.small).0.write(to: seed)
        let store = try GeoDatabaseStore(directory: directory, seed: seed, clock: ManualClock(), fileSystem: files, log: { _ in })
        // The first replace is that of the copy.
        files.failNext(.replace)
        #expect(store.openCurrent()?.lookup("8.8.8.8") != nil)
        #expect(!files.exists(store.currentURL))
        #expect(store.state().installed == nil)
        #expect(try names() == [], "no half copy is left behind")
    }

    @Test("a damaged seed is not installed, and no copy of it is left", arguments: ["trailer", "cut", "empty"])
    func aDamagedSeedIsNotInstalled(damage: String) throws {
        let dir = try scratch.directory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        var bytes = try Fixture.build(Fixture.small).0
        switch damage {
        case "trailer": bytes[bytes.count - 1] ^= 1
        case "cut": bytes = bytes.prefix(bytes.count / 2)
        default: bytes = Data()
        }
        try bytes.write(to: seed)
        let logged = LockedBox<[String]>([])
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: ManualClock()) { logged.value.append($0) }
        #expect(store.openCurrent() == nil)
        #expect(try LiveFileSystem().list(store.directory) == [])
        #expect(logged.value.count == 1 && logged.value.allSatisfy { $0.hasPrefix("The shipped database cannot be used") }, "\(logged.value)")
    }

    @Test("the store falls back to the previous database when the current one is damaged, and to the seed")
    func storeFallsBackToPreviousWhenCurrentIsDamagedAndToSeed() throws {
        let dir = try scratch.directory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        try Fixture.build(Fixture.csv(city: "Seeded")).0.write(to: seed)
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed)
        // nothing installed: the seed serves, and a private copy is made
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Seeded")
        #expect(FileManager.default.fileExists(atPath: store.currentURL.path))
        #expect(store.state().installed?.datasetMonth == "2026-10")
        // damaged current, good previous
        try Fixture.build(Fixture.csv(city: "Previous")).0.write(to: store.previousURL)
        try Data("garbage".utf8).write(to: store.currentURL)
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Previous")
        // nothing usable and no seed
        let empty = try GeoDatabaseStore(directory: dir.appendingPathComponent("empty"))
        #expect(empty.openCurrent() == nil)
    }

    @Test("a shipped database of a later month takes the place of the installed one, an earlier one does not")
    func aNewerShippedDatabaseTakesThePlaceOfTheInstalledOne() throws {
        let dir = try scratch.directory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        func ship(_ month: String, city: String) throws { try Fixture.build(Fixture.csv(city: city), month: month).0.write(to: seed) }
        func open() throws -> (String?, String?) {
            let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: ManualClock())
            return (store.openCurrent()?.lookup("8.8.8.8")?.city, store.state().installed?.datasetMonth)
        }
        try ship("2026-08", city: "First")
        #expect(try open() == ("First", "2026-08"))
        try ship("2026-10", city: "Updated app")
        #expect(try open() == ("Updated app", "2026-10"))
        try ship("2026-09", city: "Downgraded app")
        #expect(try open() == ("Updated app", "2026-10"))
    }

    @Test("after a fallback the record names the database in use, and the damaged file is not kept")
    func theRecordNamesTheDatabaseInUseAfterAFallback() throws {
        let store = try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo"))
        func install(_ month: String, city: String) throws {
            let staged = store.stagingURL()
            let (data, _) = try Fixture.build(Fixture.csv(city: city), month: month)
            try data.write(to: staged)
            let record = GeoInstallRecord(
                datasetMonth: month, sourceURL: "u", sourceSHA256: "s", fileSHA256: try GeoDatabase(data: data).contentSHA256,
                installedAt: Date(timeIntervalSince1970: 1_790_000_000), ipv4Ranges: 1, ipv6Ranges: 1)
            try store.install(staged: staged, record: record)
        }
        try install("2026-09", city: "Old")
        try install("2026-10", city: "New")
        try Data("garbage".utf8).write(to: store.currentURL)
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Old")
        #expect(store.state().installed?.datasetMonth == "2026-09", "or the updater thinks it has this month and never fetches it again")
        #expect(store.state().previous == nil)
        try install("2026-10", city: "Again")
        #expect(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city == "Old")
        // Nothing left to use: the record goes, so the month is fetched again.
        try Data("garbage".utf8).write(to: store.currentURL)
        try Data("garbage".utf8).write(to: store.previousURL)
        #expect(store.openCurrent() == nil)
        #expect(store.state().installed == nil)
    }

    @Test("an install swaps the database atomically for readers, and a corrupt state file is set aside")
    func swapIsAtomicForReadersAndCorruptStateIsSetAside() throws {
        let dir = try scratch.directory()
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"))
        try Data("{ not json".utf8).write(to: store.stateURL)
        #expect(store.state().installed == nil)
        #expect(FileManager.default.fileExists(atPath: store.stateURL.path + ".damaged"))
        func record(_ month: String) -> GeoInstallRecord {
            GeoInstallRecord(datasetMonth: month, sourceURL: "u", sourceSHA256: "s", fileSHA256: "f", installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        }
        for (month, city) in [("2026-08", "A"), ("2026-09", "B"), ("2026-10", "C")] {
            let staged = store.stagingURL()
            try Fixture.build(Fixture.csv(city: city)).0.write(to: staged)
            try store.install(staged: staged, record: record(month))
            #expect(!FileManager.default.fileExists(atPath: staged.path))
            #expect(try GeoDatabase(contentsOf: store.currentURL).lookup("8.8.8.8")?.city == city)
        }
        #expect(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city == "B")
        #expect(store.state().previous?.datasetMonth == "2026-09")
    }

    @Test("the store skips the whole-file hash only when the install record vouches for the file")
    func storeSkipsTheWholeFileHashOnlyWhenTheInstallRecordVouchesForTheFile() throws {
        let dir = try scratch.directory()
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"))
        let good = try Fixture.build(Fixture.small).0
        let staged = store.stagingURL()
        try good.write(to: staged)
        let content = try GeoDatabase(data: good).contentSHA256
        let record = GeoInstallRecord(
            datasetMonth: "2026-10", sourceURL: "u", sourceSHA256: "s", fileSHA256: content, installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        try store.install(staged: staged, record: record)
        #expect(store.openCurrent() != nil)
        // Damage inside a section, trailer untouched: vouched by the record, so it opens (lookups are bounds-checked anyway).
        var damaged = good
        damaged[good.count / 2] ^= 0x01
        try damaged.write(to: store.currentURL)
        #expect(store.openCurrent() != nil, "the recorded hash equals the file's trailer, so the 50 MB read is skipped")
        // Without a record for the file, the full hash runs and refuses it.
        try store.updateState { $0.installed = nil }
        #expect(store.openCurrent() == nil)
        // A trailer that differs from the record is refused as well.
        try store.updateState {
            $0.installed = GeoInstallRecord(
                datasetMonth: "2026-10", sourceURL: "u", sourceSHA256: "s", fileSHA256: "other", installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        }
        #expect(store.openCurrent() == nil)
    }
}
