import Clocks
import FileSystemPort
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import GeoLookup

/// CC-GEO-02, CC-GEO-03 and DIP-GEO-03: a state file that cannot be used or written must not be lost or switch the retry delay off, and a
/// cancelled check must neither install nor count as a failure.
struct GeoHiddenFailureTests {
    let scratch = ScratchFolder("geo-hidden")

    private let directory = URL(fileURLWithPath: "/geo")

    private let files = InMemoryFileSystem()

    private var stateURL: URL { directory.appendingPathComponent("geo-state.json") }

    private var keptURL: URL { directory.appendingPathComponent("geo-state.json.damaged") }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func policy() -> GeoUpdatePolicy {
        var p = GeoUpdatePolicy()
        p.minimumIPv4Ranges = 3
        p.minimumIPv6Ranges = 3
        return p
    }

    private func inMemoryStore() throws -> GeoDatabaseStore { try GeoDatabaseStore(directory: directory, clock: ManualClock(), fileSystem: files) }

    private func realStore() throws -> GeoDatabaseStore {
        try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo"), clock: ManualClock())
    }

    @Test("a damaged state file is kept aside, not overwritten", arguments: [Data("{ not json".utf8), Data(repeating: 0x20, count: 70_000)])
    func damagedStateFileIsKeptAside(damaged: Data) throws {
        let store = try inMemoryStore()
        files.seed(stateURL, damaged)
        try store.updateState { $0.lastSuccessAt = Date(timeIntervalSince1970: 1_790_000_000) }
        #expect(try files.read(keptURL) == damaged)
        #expect(store.state().lastSuccessAt != nil)
    }

    @Test("a state file that cannot be read is kept aside, not overwritten")
    func unreadableStateFileIsKeptAside() throws {
        let store = try inMemoryStore()
        files.seed(stateURL, Data("original".utf8))
        files.failNext(.read, at: stateURL, with: .permissionDenied(stateURL.path))
        try store.updateState { $0.lastFailure = "x" }
        #expect(try files.read(keptURL) == Data("original".utf8))
    }

    @Test("a damaged state file that cannot be moved is left as it is")
    func immovableDamagedStateFileIsNotOverwritten() throws {
        let store = try inMemoryStore()
        files.seed(stateURL, Data("{".utf8))
        files.failNext(.move, at: stateURL)
        files.failNext(.move, at: stateURL)
        #expect(throws: (any Error).self) { try store.updateState { $0.lastFailure = "x" } }
        #expect(try files.read(stateURL) == Data("{".utf8))
    }

    @Test("a damaged state file does not switch the retry delay off")
    func damagedStateKeepsTheBackOff() async throws {
        let store = try realStore()
        try Data("{ not json".utf8).write(to: store.stateURL)
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let downloader = FakeDownloader(clock: clock)
        let fresh = try GeoDatabaseStore(directory: store.directory, clock: clock)
        let updater = GeoDatabaseUpdater(store: fresh, downloader: downloader, clock: clock, policy: policy())
        guard case .notDue = await updater.check() else {
            Issue.record("the last attempt is unknown, so the next one waits")
            return
        }
        #expect(downloader.requested.isEmpty)
        clock.setWallClock(to: date("2026-10-15T19:00:00Z"))
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.small)))
        guard case .installed = await updater.check() else {
            Issue.record("the delay ends")
            return
        }
    }

    @Test("a state file that cannot be written does not switch the retry delay off")
    func unwritableStateKeepsTheBackOff() async throws {
        let store = FaultyStore(try realStore())
        store.failUpdateState = true
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let downloader = FakeDownloader(clock: clock)
        downloader.set("2026-10", .fail)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: policy())
        guard case .failed = await updater.check() else {
            Issue.record("the download was meant to fail")
            return
        }
        clock.setWallClock(to: date("2026-10-15T13:00:00Z"))
        guard case .notDue = await updater.check() else {
            Issue.record("an hour later is inside the retry delay")
            return
        }
        #expect(downloader.requested.count == 1)
        #expect(await updater.isDue() == false)
    }

    @Test("a check cancelled after the download installs nothing and records no failure")
    func cancelledCheckInstallsNothing() async throws {
        let store = try realStore()
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let downloader = CancellingDownloader(archive: try Fixture.gzip(Fixture.small), fails: false)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: policy())
        let outcome = await Task { await updater.check() }.value
        #expect(outcome == .failed("cancelled"))
        #expect(!FileManager.default.fileExists(atPath: store.currentURL.path))
        #expect(store.state().lastFailure == nil)
        #expect(store.state().lastAttemptAt == nil, "nothing to wait for after a cancelled check")
        #expect(await updater.isDue())
    }

    @Test("a download that fails because the check was cancelled is not a failed update")
    func cancelledDownloadIsNotAFailure() async throws {
        let store = try realStore()
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let updater = GeoDatabaseUpdater(store: store, downloader: CancellingDownloader(archive: Data(), fails: true), clock: clock, policy: policy())
        let outcome = await Task { await updater.check() }.value
        #expect(outcome == .failed("cancelled"))
        #expect(store.state().lastFailure == nil)
        #expect(await updater.isDue())
    }

    @Test("building the database stops when its task is cancelled")
    func buildStopsWhenCancelled() async throws {
        let folder = try scratch.directory()
        let archive = folder.appendingPathComponent("a.gz")
        try Fixture.gzip(Fixture.small).write(to: archive)
        let output = folder.appendingPathComponent("out.ocgeo")
        let at = date("2026-10-15T12:00:00Z")
        let build = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try GeoArchive.buildDatabase(fromGzipCSV: archive, sourceURL: "u", datasetMonth: "2026-10", builtAt: at, to: output)
        }
        await #expect(throws: CancellationError.self) { _ = try await build.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}

/// Cancels the check that is downloading, then delivers the file or the error a cancelled transport gives.
private struct CancellingDownloader: GeoDownloading {
    let archive: Data
    let fails: Bool

    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        withUnsafeCurrentTask { $0?.cancel() }
        if fails { throw GeoError.downloadFailed("network error: cancelled") }
        try archive.write(to: destination)
    }
}
