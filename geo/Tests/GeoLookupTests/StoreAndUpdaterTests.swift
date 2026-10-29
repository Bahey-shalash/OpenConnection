import Clocks
import PortsTestSupport
import XCTest

@testable import GeoLookup

private final class FakeDownloader: GeoDownloading, @unchecked Sendable {
    enum Behaviour { case serve(Data), missing, fail, hang }
    private let lock = NSLock()
    private let clock: ManualClock
    private var behaviours: [String: Behaviour] = [:]
    private(set) var requested: [URL] = []
    /// `hang` waits on `clock` (an hour of it), so a test releases the download by advancing the clock.
    init(clock: ManualClock) { self.clock = clock }
    func set(_ month: String, _ behaviour: Behaviour) {
        lock.lock()
        behaviours[month] = behaviour
        lock.unlock()
    }
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        let behaviour = lock.withLock { () -> Behaviour? in
            requested.append(url)
            return behaviours[String(url.lastPathComponent.dropFirst("dbip-city-lite-".count).prefix(7))]
        }
        switch behaviour {
        case .serve(let data): try data.write(to: destination)
        case .missing, nil: throw GeoError.notFound
        case .fail: throw GeoError.downloadFailed("network")
        case .hang: try await clock.sleep(for: 3600)
        }
    }
}

final class StoreAndUpdaterTests: GeoTestCase {
    private func policy() -> GeoUpdatePolicy {
        var p = GeoUpdatePolicy()
        p.minimumIPv4Ranges = 3
        p.minimumIPv6Ranges = 3
        return p
    }
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func csv(city: String) -> String { Fixture.small.replacingOccurrences(of: "Mountain View", with: city) }
    private func setup(now: String = "2026-10-15T12:00:00Z") throws -> (GeoDatabaseStore, FakeDownloader, ManualClock, GeoDatabaseUpdater) {
        let store = try GeoDatabaseStore(directory: try Fixture.temporaryDirectory().appendingPathComponent("geo"))
        let clock = ManualClock(now: date(now))
        let downloader = FakeDownloader(clock: clock)
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: policy())
        return (store, downloader, clock, updater)
    }

    func testMonthArithmetic() {
        XCTAssertEqual(GeoDatabaseUpdater.month(of: date("2026-01-31T23:59:59Z")), "2026-01")
        XCTAssertEqual(GeoDatabaseUpdater.month(of: date("2026-01-15T00:00:00Z"), offset: -1), "2025-12")
        XCTAssertEqual(GeoDatabaseUpdater.month(of: date("2026-12-01T00:00:00Z")), "2026-12")
    }

    func testFirstInstallRecordsHashesAndLookupWorks() async throws {
        let (store, downloader, _, updater) = try setup()
        let gz = try Fixture.gzip(csv(city: "Alpha"))
        downloader.set("2026-10", .serve(gz))
        let outcome = await updater.check()
        guard case .installed(let month, let fileHash, let sourceHash) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(month, "2026-10")
        let state = store.state()
        XCTAssertEqual(state.installed?.sourceSHA256, sourceHash)
        XCTAssertEqual(state.installed?.fileSHA256, fileHash)
        XCTAssertEqual(state.installed?.sourceURL, "https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz")
        let archive = try Fixture.temporaryDirectory().appendingPathComponent("x.gz")
        try gz.write(to: archive)
        XCTAssertEqual(sourceHash, try GeoArchive.sha256(of: archive))
        XCTAssertNil(state.previous)
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Alpha")
        XCTAssertEqual(downloader.requested.map(\.absoluteString), ["https://download.db-ip.com/free/dbip-city-lite-2026-10.csv.gz"])
        let permissions = try FileManager.default.attributesOfItem(atPath: store.currentURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        // no temporary files are left behind
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).filter { $0.hasPrefix(".incoming") }, [])
    }

    func testSameMonthIsNotFetchedAgainAndNextMonthSwapsKeepingPrevious() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        _ = await updater.check()
        let again = await updater.check()
        XCTAssertEqual(again, .upToDate(month: "2026-10"))
        let isDueNow = await updater.isDue()
        XCTAssertFalse(isDueNow)
        XCTAssertEqual(downloader.requested.count, 1)
        clock.setWallClock(to: date("2026-11-02T08:00:00Z"))
        let isDueLater = await updater.isDue()
        XCTAssertTrue(isDueLater)
        downloader.set("2026-11", .serve(try Fixture.gzip(csv(city: "Beta"))))
        guard case .installed(let month, _, _) = await updater.check() else { return XCTFail() }
        XCTAssertEqual(month, "2026-11")
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Beta")
        XCTAssertEqual(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city, "Alpha")
        XCTAssertEqual(store.state().previous?.datasetMonth, "2026-10")
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-11")
    }

    /// BUG-GEO-02: the swap is the commit. A state file that cannot be written afterwards does not turn the update into a failure.
    func testStateWriteFailureAfterTheSwapStillReportsInstalled() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        _ = await updater.check()
        // Fault injection: the state file can no longer be replaced (a non-empty directory sits in its place).
        try FileManager.default.removeItem(at: store.stateURL)
        try FileManager.default.createDirectory(at: store.stateURL, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: store.stateURL.appendingPathComponent("blocker"))
        clock.setWallClock(to: date("2026-11-02T08:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(csv(city: "Beta"))))
        guard case .installed(let month, _, _) = await updater.check() else { return XCTFail("the new database is in place, so this is an install") }
        XCTAssertEqual(month, "2026-11")
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Beta")
        XCTAssertEqual(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city, "Alpha")
        // The record is kept in memory, so the same month is not downloaded again.
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-11")
        let requests = downloader.requested.count
        let again = await updater.check()
        XCTAssertEqual(again, .upToDate(month: "2026-11"))
        XCTAssertEqual(downloader.requested.count, requests)
        // Once the state file can be written again, the record reaches the disk with the next update.
        try FileManager.default.removeItem(at: store.stateURL)
        try store.updateState { $0.lastAttemptAt = clock.now() }
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-11")
        let onDisk = try Data(contentsOf: store.stateURL)
        XCTAssertTrue(String(decoding: onDisk, as: UTF8.self).contains("2026-11"))
    }

    func testFailuresKeepTheInstalledDatabaseAndBackOff() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        _ = await updater.check()
        clock.setWallClock(to: date("2026-11-03T00:00:00Z"))
        downloader.set("2026-11", .fail)
        guard case .failed(let message) = await updater.check() else { return XCTFail() }
        XCTAssertTrue(message.contains("download failed"))
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Alpha")
        XCTAssertNotNil(store.state().lastFailure)
        // inside the retry window nothing is requested
        let before = downloader.requested.count
        clock.setWallClock(to: date("2026-11-03T01:00:00Z"))
        guard case .notDue = await updater.check() else { return XCTFail() }
        XCTAssertEqual(downloader.requested.count, before)
        // after the window, and recovering
        clock.setWallClock(to: date("2026-11-03T07:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(csv(city: "Beta"))))
        guard case .installed = await updater.check() else { return XCTFail() }
        XCTAssertNil(store.state().lastFailure)
    }

    func testForceIgnoresTheSchedule() async throws {
        let (_, downloader, _, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        _ = await updater.check()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Gamma"))))
        guard case .installed = await updater.check(force: true) else { return XCTFail() }
        XCTAssertEqual(downloader.requested.count, 2)
    }

    func testMonthNotPublishedYetFallsBackToThePreviousMonthOnce() async throws {
        let (store, downloader, clock, updater) = try setup(now: "2026-11-01T00:30:00Z")
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        // 2026-11 is missing: the previous month is installed, then the missing month is retried on the long delay
        guard case .installed(let month, _, _) = await updater.check() else { return XCTFail() }
        XCTAssertEqual(month, "2026-10")
        XCTAssertEqual(downloader.requested.map { $0.lastPathComponent }, ["dbip-city-lite-2026-11.csv.gz", "dbip-city-lite-2026-10.csv.gz"])
        clock.setWallClock(to: date("2026-11-01T06:00:00Z"))
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-10")
        let outcome = await updater.check()
        // not published: the previous month is already installed, so only a note is recorded
        XCTAssertTrue(
            [GeoUpdateOutcome.notPublished].contains(outcome)
                || {
                    if case .notDue = outcome { return true }
                    return false
                }(), "\(outcome)")
    }

    func testNothingPublishedAtAllReportsNotPublishedAndRetriesDaily() async throws {
        let (store, downloader, clock, updater) = try setup(now: "2026-11-01T00:30:00Z")
        let first = await updater.check()
        XCTAssertEqual(first, .notPublished)
        XCTAssertNil(store.state().installed)
        clock.setWallClock(to: date("2026-11-01T20:00:00Z"))
        guard case .notDue = await updater.check() else { return XCTFail() }
        clock.setWallClock(to: date("2026-11-02T01:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(csv(city: "Delta"))))
        guard case .installed = await updater.check() else { return XCTFail() }
    }

    func testImplausibleOrDamagedDatasetsAreRefused() async throws {
        let (store, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .serve(try Fixture.gzip(csv(city: "Alpha"))))
        _ = await updater.check()
        let before = store.state().installed
        // garbage that is not gzip
        clock.setWallClock(to: date("2026-11-02T00:00:00Z"))
        downloader.set("2026-11", .serve(Data("<html>an error page</html>".utf8)))
        guard case .failed(let m1) = await updater.check() else { return XCTFail() }
        XCTAssertTrue(m1.contains("refused"), m1)
        // valid but far too small
        clock.setWallClock(to: date("2026-11-02T07:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip("1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n::,ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,,,1,2\n")))
        guard case .failed(let m2) = await updater.check() else { return XCTFail() }
        XCTAssertTrue(m2.contains("notPlausible"), m2)
        // unsorted rows
        clock.setWallClock(to: date("2026-11-02T14:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip("2.0.0.0,2.0.0.255,OC,AU,Q,C,1,2\n1.0.0.0,1.0.0.255,OC,AU,Q,C,1,2\n")))
        guard case .failed = await updater.check() else { return XCTFail() }
        XCTAssertEqual(store.state().installed, before)
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Alpha")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.previousURL.path))
    }

    func testShrinkAgainstInstalledIsRefused() async throws {
        let store = try GeoDatabaseStore(directory: try Fixture.temporaryDirectory().appendingPathComponent("geo"))
        let clock = ManualClock(now: date("2026-10-15T12:00:00Z"))
        let downloader = FakeDownloader(clock: clock)
        var strict = policy()
        strict.minimumFractionOfInstalled = 0.9
        let updater = GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: strict)
        downloader.set("2026-10", .serve(try Fixture.gzip(Fixture.synthetic(count: 40))))
        let outcome = await updater.check()
        if case .installed = outcome {} else { XCTFail("\(outcome)") }
        clock.setWallClock(to: date("2026-11-05T00:00:00Z"))
        downloader.set("2026-11", .serve(try Fixture.gzip(Fixture.synthetic(count: 10))))
        guard case .failed(let message) = await updater.check() else { return XCTFail() }
        XCTAssertTrue(message.contains("notPlausible"), message)
    }

    func testConcurrentChecksDoNotOverlap() async throws {
        let (_, downloader, clock, updater) = try setup()
        downloader.set("2026-10", .hang)
        async let first = updater.check()
        await clock.waitForSleepers()  // the first check is inside its download
        let second = await updater.check(force: true)
        XCTAssertEqual(second, .failed("an update is already running"))
        clock.advance(by: 3600)
        _ = await first
    }

    func testStoreFallsBackToPreviousWhenCurrentIsDamagedAndToSeed() throws {
        let dir = try Fixture.temporaryDirectory()
        let seed = dir.appendingPathComponent("seed.ocgeo")
        try Fixture.build(csv(city: "Seeded")).0.write(to: seed)
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"), seed: seed)
        // nothing installed: the seed serves, and a private copy is made
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Seeded")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.currentURL.path))
        XCTAssertEqual(store.state().installed?.datasetMonth, "2026-10")
        // damaged current, good previous
        try Fixture.build(csv(city: "Previous")).0.write(to: store.previousURL)
        try Data("garbage".utf8).write(to: store.currentURL)
        XCTAssertEqual(store.openCurrent()?.lookup("8.8.8.8")?.city, "Previous")
        // nothing usable and no seed
        let empty = try GeoDatabaseStore(directory: dir.appendingPathComponent("empty"))
        XCTAssertNil(empty.openCurrent())
    }

    func testSwapIsAtomicForReadersAndCorruptStateIsIgnored() throws {
        let dir = try Fixture.temporaryDirectory()
        let store = try GeoDatabaseStore(directory: dir.appendingPathComponent("geo"))
        try Data("{ not json".utf8).write(to: store.stateURL)
        XCTAssertEqual(store.state(), GeoState())
        func record(_ month: String) -> GeoInstallRecord {
            GeoInstallRecord(datasetMonth: month, sourceURL: "u", sourceSHA256: "s", fileSHA256: "f", installedAt: Date(), ipv4Ranges: 1, ipv6Ranges: 1)
        }
        for (month, city) in [("2026-08", "A"), ("2026-09", "B"), ("2026-10", "C")] {
            let staged = store.stagingURL()
            try Fixture.build(csv(city: city)).0.write(to: staged)
            try store.install(staged: staged, record: record(month))
            XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
            XCTAssertEqual(try GeoDatabase(contentsOf: store.currentURL).lookup("8.8.8.8")?.city, city)
        }
        XCTAssertEqual(try GeoDatabase(contentsOf: store.previousURL).lookup("8.8.8.8")?.city, "B")
        XCTAssertEqual(store.state().previous?.datasetMonth, "2026-09")
    }
}

final class BundledDatabaseTests: XCTestCase {
    /// Runs only when the downloaded database is present (it is not part of source archives).
    func testBundledDatabaseSpotChecks() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Data/geoip.ocgeo")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("geo/Data/geoip.ocgeo is not present") }
        let db = try GeoDatabase(contentsOf: url)
        XCTAssertEqual(db.metadata.licence, GeoSource.licence)
        XCTAssertEqual(db.metadata.attribution, GeoSource.attribution)
        XCTAssertTrue(db.metadata.sourceURL.hasPrefix("https://download.db-ip.com/free/dbip-city-lite-"))
        XCTAssertGreaterThan(db.ipv4Ranges, 3_000_000)
        XCTAssertGreaterThan(db.ipv6Ranges, 3_000_000)
        XCTAssertEqual(db.lookup("8.8.8.8")?.countryCode, "US")
        XCTAssertEqual(db.lookup("1.1.1.1")?.countryCode, "AU")
        XCTAssertNotNil(db.lookup("2606:4700:4700::1111")?.countryCode)
        XCTAssertNil(db.lookup("0.0.0.0"))
        let located = db.lookup("8.8.8.8")
        XCTAssertNotNil(located?.latitude)
        XCTAssertNotNil(located?.longitude)
        let started = Date()
        var found = 0
        for i in 0..<100_000 { if db.lookup(ipv4: UInt32(truncatingIfNeeded: i &* 42_949) &+ 16_777_216) != nil { found += 1 } }
        XCTAssertGreaterThan(found, 10_000)
        print("bundled lookups: 100000 in \(Date().timeIntervalSince(started)) s")
    }
}
