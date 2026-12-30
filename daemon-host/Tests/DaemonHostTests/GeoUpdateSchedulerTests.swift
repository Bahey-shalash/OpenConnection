import FileSystemPort
import Foundation
import GeoLookup
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DaemonHost

struct GeoUpdateSchedulerTests {
    private let scratch = ScratchFolder("daemon-geo-scheduler")
    private let clock = ManualClock()
    private let downloader = FakeDownloader()

    private func store() throws -> GeoDatabaseStore {
        try GeoDatabaseStore(directory: try scratch.privateDirectory().appendingPathComponent("geo"), clock: clock, fileSystem: LiveFileSystem())
    }

    private func updater(_ store: GeoDatabaseStore) -> GeoDatabaseUpdater {
        GeoDatabaseUpdater(store: store, downloader: downloader, clock: clock, policy: GeoFixture.lowFloors())
    }

    @Test("the scheduler checks after the start delay, installs and notifies")
    func schedulerChecksAfterTheStartDelayInstallsAndNotifies() async throws {
        let store = try store()
        let provider = GeoDatabaseProvider(store: store)
        let scheduler = GeoUpdateScheduler(updater: updater(store), provider: provider, clock: clock, startDelay: 100, checkInterval: 3_600)
        let installed = CallCounter()
        await scheduler.setInstalledHandler { installed.next() }
        downloader.serve("2027-01", try GeoFixture.gzip(GeoFixture.csv))
        await scheduler.start()
        await scheduler.start()
        await clock.waitForSleepers(1)
        #expect(clock.sleeperCount == 1, "one loop, however often it is started")
        clock.advance(by: 99)
        await clock.waitForSleepers(1)  // it reads the clock every minute
        #expect(clock.sleeperCount == 1, "waits for the start delay first")
        #expect(downloader.requested.isEmpty)
        clock.advance(by: 1)
        await clock.waitForSleepers(1)
        let first = await scheduler.lastOutcome
        guard case .installed(let month, _, _)? = first else {
            Issue.record("\(String(describing: first))")
            return
        }
        #expect(month == "2027-01")
        #expect(installed.count == 1)
        #expect(provider.location(forAddress: "198.51.100.5")?.city == "Zurich")
        // the next check finds nothing due and does not touch the network
        clock.advance(by: 3_600)
        await clock.waitForSleepers(1)
        let second = await scheduler.checks
        #expect(second == 2)
        let outcome = await scheduler.lastOutcome
        #expect(outcome == .upToDate(month: "2027-01"))
        #expect(downloader.requested.count == 1)
        // a month later the same schedule fetches the new file, keeps the old one as the previous
        downloader.serve("2027-02", try GeoFixture.gzip(GeoFixture.csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,Bern")))
        clock.advance(by: 40 * 86_400)
        await clock.waitForSleepers(1)
        let third = await scheduler.checks
        #expect(third == 3, "one check per wake, however far the clock jumped")
        #expect(provider.location(forAddress: "198.51.100.5")?.city == "Bern")
        #expect(installed.count == 2)
        #expect(try GeoDatabase(contentsOf: store.previousURL).lookup("198.51.100.5")?.city == "Zurich")
        #expect(store.state().installed?.datasetMonth == "2027-02")
        await scheduler.stop()
        let running = await scheduler.isRunning
        #expect(!running)
    }

    /// Regression: a stop that came before the loop created its sleeper used to wait out the whole start delay, hanging the
    /// daemon's shutdown (seen as an intermittent hang of the host's integration tests).
    @Test("a stop right after the start returns without waiting out the delay")
    func stopRightAfterTheStartReturnsWithoutWaitingOutTheDelay() async throws {
        let store = try store()
        let scheduler = GeoUpdateScheduler(updater: updater(store), provider: GeoDatabaseProvider(store: store), clock: clock, startDelay: 120)
        // The clock never moves, so only a stop that cancels the sleep can return; a stop that waits out the delay misses the bound.
        let stopped = Occurrence()
        Task {
            for _ in 0..<20 {
                await scheduler.start()
                await scheduler.stop()
            }
            stopped.fulfill()
        }
        await stopped.wait(timeout: .seconds(5), "every stop returned")
        #expect(clock.sleeperCount == 0)
    }

    @Test("the scheduler keeps running after a failure and a forced check goes on")
    func schedulerKeepsRunningAfterAFailureAndAForcedCheckGoesOn() async throws {
        let store = try store()
        let provider = GeoDatabaseProvider(store: store)
        let scheduler = GeoUpdateScheduler(updater: updater(store), provider: provider, clock: clock)
        // nothing is published
        let first = await scheduler.checkNow()
        #expect(first == .notPublished)
        downloader.serve("2027-01", Data("not gzip".utf8))
        let forced = await scheduler.checkNow(force: true)
        guard case .failed = forced else {
            Issue.record("\(forced)")
            return
        }
        #expect(!provider.hasDatabase)
        downloader.serve("2027-01", try GeoFixture.gzip(GeoFixture.csv))
        let good = await scheduler.checkNow(force: true)
        guard case .installed = good else {
            Issue.record("\(good)")
            return
        }
        #expect(provider.hasDatabase)
    }
}
