import Clocks
import FileSystemPort
import PortsTestSupport
import XCTest

@testable import GeoLookup

/// DIP-GEO-01: the store's writes, swap, copies, listing and removals go through `FileSystem`, and the updater talks to a `GeoStoring`.
/// The in-memory file system makes each of them fail on its own; `install` never looks inside the files it moves, so plain bytes do.
final class GeoStoreFaultTests: XCTestCase {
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

    func testAFailedSwapLeavesTheCurrentDatabaseAndTheStateAsTheyWere() throws {
        let store = try store()
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.swap)
        XCTAssertThrowsError(try store.install(staged: staged, record: record("2026-10"))) {
            XCTAssertEqual($0 as? GeoError, .downloadFailed("database could not be swapped in"))
        }
        XCTAssertEqual(try text(store.currentURL), "A")
        XCTAssertEqual(try text(staged), "B", "the staged file is still there for the updater to discard")
        XCTAssertFalse(files.exists(store.previousURL))
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-09")
        XCTAssertNil(store.state().previous)
    }

    /// BUG-GEO-02 through the fake: the swap is the commit, so a state file that cannot be written does not make the install fail.
    func testAFailedStateWriteAfterTheSwapStillInstallsAndKeepsTheRecordInMemory() throws {
        let store = try store()
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        files.failNext(.replace, at: store.stateURL)
        XCTAssertNoThrow(try store.install(staged: stage(store, "B"), record: record("2026-10")))
        XCTAssertEqual(try text(store.currentURL), "B")
        XCTAssertEqual(try text(store.previousURL), "A")
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-10")
        XCTAssertEqual(store.state().previous?.datasetMonth, "2026-09")
        try store.updateState { $0.lastAttemptAt = Date(timeIntervalSince1970: 1_790_100_000) }
        let onDisk = String(decoding: try files.read(store.stateURL), as: UTF8.self)
        XCTAssertTrue(onDisk.contains("2026-10") && onDisk.contains("lastAttemptAt"), "the record reaches the disk with the next update")
    }

    func testAFailedStateWriteIsReportedByUpdateState() throws {
        let store = try store()
        files.failNext(.replace, at: store.stateURL)
        XCTAssertThrowsError(try store.updateState { $0.lastFailure = "x" })
        XCTAssertNil(store.state().lastFailure, "nothing was kept in memory for a write that was not an install")
    }

    /// Where the volume cannot swap, the install is a copy to the previous name and one rename: nothing is lost on the way.
    func testWithoutAnAtomicSwapTheCurrentDatabaseMovesToPreviousAndTheStagedOneTakesItsPlace() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        try store.install(staged: stage(store, "B"), record: record("2026-10"))
        XCTAssertEqual(try text(store.currentURL), "B")
        XCTAssertEqual(try text(store.previousURL), "A")
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-10")
        XCTAssertEqual(store.state().previous?.datasetMonth, "2026-09")
        XCTAssertEqual(try names(), ["geo-state.json", "geoip.ocgeo", "geoip.ocgeo.previous"], "no staged or temporary file is left behind")
        XCTAssertEqual(try files.attributes(store.currentURL).mode, 0o600)
    }

    func testTheFallbackFailingToCopyChangesNothing() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.copy)
        XCTAssertThrowsError(try store.install(staged: staged, record: record("2026-10")))
        XCTAssertEqual(try text(store.currentURL), "A")
        XCTAssertFalse(files.exists(store.previousURL))
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-09")
    }

    func testTheFallbackFailingToRenameTheStagedFileLeavesTheCurrentDatabaseInPlace() throws {
        let store = try store()
        files.swapSupported = false
        try store.install(staged: stage(store, "A"), record: record("2026-09"))
        let staged = stage(store, "B")
        files.failNext(.move, at: staged)
        XCTAssertThrowsError(try store.install(staged: staged, record: record("2026-10")))
        XCTAssertEqual(try text(store.currentURL), "A")
        XCTAssertEqual(try text(store.previousURL), "A", "at worst the previous database is a copy of the current one")
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-09")
        XCTAssertFalse(try names().contains { $0.hasPrefix(".previous-") }, "the temporary copy is gone")
    }

    func testAFirstInstallThatCannotBeRenamedFails() throws {
        let store = try store()
        let staged = stage(store, "A")
        files.failNext(.move, at: staged)
        XCTAssertThrowsError(try store.install(staged: staged, record: record("2026-09"))) {
            XCTAssertEqual($0 as? GeoError, .downloadFailed("database could not be installed"))
        }
        XCTAssertFalse(files.exists(store.currentURL))
    }

    func testOpeningTheStoreRemovesWhatAStoppedUpdateLeftBehind() throws {
        let first = try store()
        files.seed(first.currentURL, Data("A".utf8))
        files.seed(directory.appendingPathComponent(".incoming-1.tmp"), Data("half".utf8))
        files.seed(directory.appendingPathComponent(".geo-state.json.2.tmp"), Data("{".utf8))
        files.seed(directory.appendingPathComponent(".previous-3.tmp"), Data("A".utf8))
        _ = try store()
        XCTAssertEqual(try names(), ["geoip.ocgeo"])
    }

    func testADirectoryThatCannotBeListedStillOpens() throws {
        files.seed(directory.appendingPathComponent(".incoming-1.tmp"), Data("half".utf8))
        files.failNext(.list, at: directory)
        let store = try store()
        XCTAssertEqual(store.state(), GeoState())
        XCTAssertTrue(files.exists(directory.appendingPathComponent(".incoming-1.tmp")), "nothing is removed that could not be listed")
    }

    func testTheSeedInstallRecordIsStampedWithTheInjectedClock() throws {
        let dir = try Fixture.temporaryDirectory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        try Fixture.build(Fixture.small).0.write(to: seed)
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_795_000_000))
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed, clock: clock)
        XCTAssertNotNil(store.openCurrent())
        XCTAssertEqual(store.state().installed?.installedAt, clock.now())
    }
}

/// A store whose install or state write can be told to fail, over a real one (building a database needs real files).
private final class FaultyStore: GeoStoring, @unchecked Sendable {
    let base: GeoDatabaseStore
    private let lock = NSLock()
    private var discarded: [URL] = []
    var failInstall = false
    var failUpdateState = false
    var discardedCount: Int { lock.withLock { discarded.count } }
    init(_ base: GeoDatabaseStore) { self.base = base }
    func state() -> GeoState { base.state() }
    func updateState(_ change: (inout GeoState) -> Void) throws {
        if failUpdateState { throw GeoError.downloadFailed("injected") }
        try base.updateState(change)
    }
    func stagingURL() -> URL { base.stagingURL() }
    func install(staged: URL, record: GeoInstallRecord) throws {
        if failInstall { throw GeoError.downloadFailed("injected") }
        try base.install(staged: staged, record: record)
    }
    func discard(_ staged: URL) {
        lock.withLock { discarded.append(staged) }
        base.discard(staged)
    }
}

final class GeoUpdaterWithAFaultyStoreTests: GeoTestCase {
    private struct Serving: GeoDownloading {
        let archive: Data
        func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws { try archive.write(to: destination) }
    }

    private func setup() throws -> (FaultyStore, GeoDatabaseUpdater) {
        var policy = GeoUpdatePolicy()
        policy.minimumIPv4Ranges = 3
        policy.minimumIPv6Ranges = 3
        let faulty = FaultyStore(try GeoDatabaseStore(directory: try Fixture.temporaryDirectory().appendingPathComponent("geo")))
        let clock = ManualClock(now: ISO8601DateFormatter().date(from: "2026-10-15T12:00:00Z")!)
        let updater = GeoDatabaseUpdater(store: faulty, downloader: Serving(archive: try Fixture.gzip(Fixture.small)), clock: clock, policy: policy)
        return (faulty, updater)
    }

    func testAFailedInstallIsReportedAndLeavesTheStateAlone() async throws {
        let (store, updater) = try setup()
        store.failInstall = true
        guard case .failed(let message) = await updater.check() else { return XCTFail("the install was meant to fail") }
        XCTAssertTrue(message.contains("update refused"), message)
        XCTAssertNil(store.state().installed)
        XCTAssertEqual(store.discardedCount, 2, "the download and the built database are both discarded")
        XCTAssertNotNil(store.state().lastFailure)
    }

    func testAStateFileThatCannotBeWrittenDoesNotStopTheUpdate() async throws {
        let (store, updater) = try setup()
        store.failUpdateState = true
        guard case .installed = await updater.check() else { return XCTFail("the install does not depend on the attempt record") }
        XCTAssertEqual(store.discardedCount, 2)
        XCTAssertNotNil(store.base.openCurrent())
    }
}
