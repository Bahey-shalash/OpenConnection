import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GeoDatabaseUpdaterTests {
    let scratch = ScratchFolder("geo-updater")

    private func policy() -> GeoUpdatePolicy {
        var p = GeoUpdatePolicy()
        p.minimumIPv4Ranges = 3
        p.minimumIPv6Ranges = 3
        return p
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func setup(now: String = "2026-10-15T12:00:00Z") throws -> (GeoDatabaseStore, FakeDownloader, ManualClock, GeoDatabaseUpdater) {
        let store = try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo"))
        let clock = ManualClock(now: date(now))
        let downloader = FakeDownloader(clock: clock)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: policy())
        return (store, downloader, clock, updater)
    }

    @Test("the dataset month is taken from the date in UTC")
    func monthArithmetic() {
        #expect(GeoDatabaseUpdater.month(of: date("2026-01-31T23:59:59Z")) == "2026-01")
        #expect(GeoDatabaseUpdater.month(of: date("2026-01-15T00:00:00Z"), offset: -1) == "2025-12")
        #expect(GeoDatabaseUpdater.month(of: date("2026-12-01T00:00:00Z")) == "2026-12")
    }

    @Test("a first install records the hashes and lookups work")
    func firstInstallRecordsHashesAndLookupWorks() async throws {
        let (store, downloader, _, updater) = try setup()
        let gz = try Fixture.gzip(Fixture.csv(city: "Alpha"))
        downloader.set("2026-10", .serve(gz))
        let outcome = await updater.check()
        guard case .installed(let month, let fileHash, let sourceHash) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(month == "2026-10")
        let state = store.state()
        #expect(state.installed?.sourceSHA256 == sourceHash)
        #expect(state.installed?.fileSHA256 == fileHash)
        #expect(state.installed?.sourceURL == "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz")
        let archive = try scratch.directory().appendingPathComponent("x.gz")
        try gz.write(to: archive)
        #expect(try sourceHash == GeoArchive.sha256(of: archive))
        #expect(state.previous == nil)
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Alpha")
        #expect(downloader.requested.map(\.absoluteString) == ["https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz"])
        let permissions = try FileManager.default.attributesOfItem(atPath: store.currentURL.path)[.posixPermissions] as? NSNumber
        #expect(permissions?.intValue == 0o600)
        // no temporary files are left behind
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).filter { $0.hasPrefix(".incoming") } == [])
    }

    @Test("the same month is not fetched again, and the next month swaps in and keeps the previous one")
    func sameMonthIsNotFetchedAgainAndNextMonthSwapsKeepingPrevious() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        _ = await updater.check()
        let again = await updater.check()
        #expect(again == .upToDate(month: "2026-10"))
        let isDueNow = await updater.isDue()
        #expect(!isDueNow)
        #expect(downloader.requested.count == 1)
        clock.setWallClock(to: date("2026-11-02T08:00:00Z"))
        let isDueLater = await updater.isDue()
        #expect(isDueLater)
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.csv(city: "Beta"))))
        guard case .installed(let month, _, _) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(month == "2026-11")
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Beta")
        #expect(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city == "Alpha")
        #expect(store.state().previous?.datasetMonth == "2026-10")
        #expect(store.state().installed?.datasetMonth == "2026-11")
    }

    /// BUG-GEO-02: the swap is the commit. A state file that cannot be written afterwards does not turn the update into a failure.
    @Test("a state write failure after the swap still reports installed")
    func stateWriteFailureAfterTheSwapStillReportsInstalled() async throws {
        let files = StateWriteRefusingFileSystem()
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let store = try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo"), clock: clock, fileSystem: files)
        let downloader = FakeDownloader(clock: clock)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: policy())
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        _ = await updater.check()
        // Fault injection: the state file can no longer be replaced.
        files.refuses = true
        clock.setWallClock(to: date("2026-11-02T08:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.csv(city: "Beta"))))
        guard case .installed(let month, _, _) = await updater.check() else {
            Issue.record("the new database is in place, so this is an install")
            return
        }
        #expect(month == "2026-11")
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Beta")
        #expect(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city == "Alpha")
        // The record is kept in memory, so the same month is not downloaded again.
        #expect(store.state().installed?.datasetMonth == "2026-11")
        let requests = downloader.requested.count
        let again = await updater.check()
        #expect(again == .upToDate(month: "2026-11"))
        #expect(downloader.requested.count == requests)
        // Once the state file can be written again, the record reaches the disk with the next update.
        files.refuses = false
        try store.updateState { $0.lastAttemptAt = clock.now() }
        #expect(store.state().installed?.datasetMonth == "2026-11")
        let onDisk = try Data(contentsOf: store.stateURL)
        #expect(String(decoding: onDisk, as: UTF8.self).contains("2026-11"))
    }

    @Test("a failure while the clock was ahead does not hold updates back once the clock is right again")
    func failureWhileTheClockWasAheadDoesNotHoldUpdatesBack() async throws {
        let (_, downloader, clock, updater) = try setup()
        clock.setWallClock(to: date("2026-11-15T12:00:00Z"))
        downloader.set("2026-11", .fail)
        _ = await updater.check()
        clock.setWallClock(to: date("2026-10-15T12:00:00Z"))
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        #expect(await updater.isDue())
        guard case .installed(let month, _, _) = await updater.check() else {
            Issue.record("the update must run")
            return
        }
        #expect(month == "2026-10")
    }

    @Test("failures keep the installed database and back off")
    func failuresKeepTheInstalledDatabaseAndBackOff() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        _ = await updater.check()
        clock.setWallClock(to: date("2026-11-03T00:00:00Z"))
        downloader.set("2026-11", .fail)
        guard case .failed(let message) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(message.contains("download failed"))
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Alpha")
        #expect(store.state().lastFailure != nil)
        // inside the retry window nothing is requested
        let before = downloader.requested.count
        clock.setWallClock(to: date("2026-11-03T01:00:00Z"))
        guard case .notDue = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(downloader.requested.count == before)
        // after the window, and recovering
        clock.setWallClock(to: date("2026-11-03T07:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.csv(city: "Beta"))))
        guard case .installed = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(store.state().lastFailure == nil)
    }

    @Test("force ignores the schedule")
    func forceIgnoresTheSchedule() async throws {
        let (_, downloader, _, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        _ = await updater.check()
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Gamma"))))
        guard case .installed = await updater.check(force: true) else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(downloader.requested.count == 2)
    }

    @Test("a month that is not published yet falls back to the previous month once")
    func monthNotPublishedYetFallsBackToThePreviousMonthOnce() async throws {
        let (store, downloader, clock, updater) = try setup(now: "2026-11-01T00:30:00Z")
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        // 2026-11 is missing: the previous month is installed, then the missing month is retried on the long delay
        guard case .installed(let month, _, _) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(month == "2026-10")
        #expect(downloader.requested.map { $0.lastPathComponent } == ["dbip-city-lite-2026-11.csv.gz", "dbip-city-lite-2026-10.csv.gz"])
        clock.setWallClock(to: date("2026-11-01T06:00:00Z"))
        #expect(store.state().installed?.datasetMonth == "2026-10")
        let outcome = await updater.check()
        // not published: the previous month is already installed, so only a note is recorded
        #expect(
            [GeoUpdateOutcome.notPublished].contains(outcome)
                || {
                    if case .notDue = outcome { return true }
                    return false
                }(), "\(outcome)")
    }

    @Test("nothing published at all reports not published and retries daily")
    func nothingPublishedAtAllReportsNotPublishedAndRetriesDaily() async throws {
        let (store, downloader, clock, updater) = try setup(now: "2026-11-01T00:30:00Z")
        let first = await updater.check()
        #expect(first == .notPublished)
        #expect(store.state().installed == nil)
        clock.setWallClock(to: date("2026-11-01T20:00:00Z"))
        guard case .notDue = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        clock.setWallClock(to: date("2026-11-02T01:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.csv(city: "Delta"))))
        guard case .installed = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
    }

    @Test("implausible or damaged datasets are refused")
    func implausibleOrDamagedDatasetsAreRefused() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.csv(city: "Alpha"))))
        _ = await updater.check()
        let before = store.state().installed
        // garbage that is not gzip
        clock.setWallClock(to: date("2026-11-02T00:00:00Z"))
        downloader.set("2026-11", .serve(Data("<html>an error page</html>".utf8)))
        guard case .failed(let m1) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(m1.contains("refused"), "\(m1)")
        // valid but far too small
        clock.setWallClock(to: date("2026-11-02T07:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n::,ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,,,1,2\n")))
        guard case .failed(let m2) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(m2.contains("notPlausible"), "\(m2)")
        // unsorted rows
        clock.setWallClock(to: date("2026-11-02T14:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip("2.0.0.0,2.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n")))
        guard case .failed = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(store.state().installed == before)
        #expect(store.openCurrent()?.lookup("8.8.8.8")?.city == "Alpha")
        #expect(!FileManager.default.fileExists(atPath: store.previousURL.path))
    }

    @Test("a dataset that shrinks too far against the installed one is refused")
    func shrinkAgainstInstalledIsRefused() async throws {
        let store = try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo"))
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let downloader = FakeDownloader(clock: clock)
        var strict = policy()
        strict.minimumFractionOfInstalled = 0.9
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: strict)
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.synthetic(count: 40))))
        let outcome = await updater.check()
        if case .installed = outcome {} else { Issue.record("\(outcome)") }
        clock.setWallClock(to: date("2026-11-05T00:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.synthetic(count: 10))))
        guard case .failed(let message) = await updater.check() else {
            Issue.record("unexpected outcome")
            return
        }
        #expect(message.contains("notPlausible"), "\(message)")
    }

    @Test("concurrent checks do not overlap")
    func concurrentChecksDoNotOverlap() async throws {
        let (_, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .hang)
        async let first = updater.check()
        await clock.waitForSleepers()  // the first check is inside its download
        let second = await updater.check(force: true)
        #expect(second == .failed("an update is already running"))
        clock.advance(by: 3600)
        _ = await first
    }

    private func faultySetup() throws -> (FaultyStore, GeoDatabaseUpdater) {
        let faulty = FaultyStore(try GeoDatabaseStore(directory: try scratch.directory().appendingPathComponent("geo")))
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let updater = GeoDatabaseUpdater(store: faulty, downloader: ServingDownloader(archive: try Fixture.gzip(Fixture.small)), clock: clock, policy: policy())
        return (faulty, updater)
    }

    @Test("a failed install is reported and leaves the state alone")
    func failedInstallIsReportedAndLeavesTheStateAlone() async throws {
        let (store, updater) = try faultySetup()
        store.failInstall = true
        guard case .failed(let message) = await updater.check() else {
            Issue.record("the install was meant to fail")
            return
        }
        #expect(message.contains("update refused"), "\(message)")
        #expect(store.state().installed == nil)
        #expect(store.discardedCount == 2, "the download and the built database are both discarded")
        #expect(store.state().lastFailure != nil)
    }

    @Test("a state file that cannot be written does not stop the update")
    func stateFileThatCannotBeWrittenDoesNotStopTheUpdate() async throws {
        let (store, updater) = try faultySetup()
        store.failUpdateState = true
        guard case .installed = await updater.check() else {
            Issue.record("the install does not depend on the attempt record")
            return
        }
        #expect(store.discardedCount == 2)
        #expect(store.base.openCurrent() != nil)
    }
}
