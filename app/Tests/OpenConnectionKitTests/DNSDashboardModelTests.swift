import PortsTestSupport
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Synchronization
import Testing

/// The DNS dashboard's model with a fake DNS source: the subscription, the log and the cards.
@MainActor struct DNSDashboardModelTests {
    func make(_ entries: [DNSLogEntry] = []) throws -> (DNSDashboardModel, FakeDNS) {
        let fake = try FakeDNS()
        fake.set(entries)
        let m = DNSDashboardModel()
        m.source = fake
        return (m, fake)
    }

    @Test("starting subscribes, fills the log and builds the cards")
    func startSubscribesFillsTheLogAndBuildsTheCards() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1), try FakeDNS.entry(2)])
        await m.acquire()
        #expect(m.subscribed)
        #expect(fake.hasHandler)
        #expect(m.entries.map(\.sequence) == [1, 2])
        #expect(m.lastSequence == 2)
        #expect(m.summary?.queryCount == 10)
        #expect(m.cards.map(\.kind) == [.primary, .secondary])
        #expect(abs((m.cards[0].averageMilliseconds ?? 0) - 20) <= 0.001)
        #expect(m.cards[1].failovers == 4)
        #expect(m.failovers == 4)
        #expect(abs((m.cards[1].successRate ?? 0) - 0.75) <= 0.001)
        #expect(m.queriesByProtocol.map(\.name) == ["https", "tls"])
        #expect(m.routes.map(\.count) == [2, 8])
    }

    /// With the proxy off for 40 minutes the page called its last report "the last 2 minutes".
    @Test("numbers of a proxy that stopped are called by their time, and not the last two minutes", .shippedCatalogue())
    func oldNumbersAreCalledByTheirTime() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let m = DNSDashboardModel(clock: ManualClock(now: now))
        var report = try FakeDNS.snapshot(queries: 9)
        report.receivedAt = now.addingTimeInterval(-60)
        m.apply(report)
        let live = "What your apps looked up in the last 2 minutes."
        #expect(m.period(proxyRuns: true) == live)
        #expect(m.period(proxyRuns: false) != live, "it was turned off a moment ago")
        report.stale = true
        report.receivedAt = now.addingTimeInterval(-3 * 86_400)
        m.apply(report)
        let end = report.receivedAt?.formatted(date: .abbreviated, time: .shortened) ?? ""
        #expect(m.period(proxyRuns: true) == "What your apps looked up in the 2 minutes before \(end).")
    }

    /// The page opened with "Connect the background service" for a moment, although it was there.
    @Test("a page that opens is reading, and says that the service is missing only when it is")
    func openingPageIsReading() async throws {
        let (m, fake) = try make([])
        #expect(!m.reading)
        let seen = Mutex(false)
        fake.whileSubscribing = {
            let reading = await m.reading
            seen.withLock { $0 = reading }
        }
        await m.acquire()
        #expect(seen.withLock { $0 })
        #expect(!m.reading)
        let live = m.status
        m.source = nil
        #expect(m.status != live, "it no longer says that it is live")
    }

    @Test("the filters of the log are active until they are reset")
    func logFiltersReset() throws {
        let (m, _) = try make([])
        #expect(!m.filtersActive)
        m.errorsOnly = true
        m.filterText = "example"
        #expect(m.filtersActive)
        m.resetFilters()
        #expect(!m.filtersActive && m.filterText.isEmpty)
    }

    /// The page said "Nothing has been blocked here yet" under a count of two.
    @Test("a site blocked before the page opened is not denied by the page")
    func whatWasBlockedBeforeIsNotDenied() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        #expect(!m.blockedUnseen, "nothing was blocked")
        fake.snapshot = try FakeDNS.snapshot(queries: 10, blocked: 2)
        await m.refreshMetrics()
        #expect(m.blockedUnseen && m.topBlocked.isEmpty)
        await m.release()

        let (seen, source) = try make([try FakeDNS.entry(1, outcome: "blocked", name: "ads.example.com")])
        source.snapshot = try FakeDNS.snapshot(queries: 10, blocked: 2)
        await seen.acquire()
        #expect(!seen.blockedUnseen && seen.topBlocked.map(\.name) == ["ads.example.com"])
        await seen.release()
    }

    @Test("a page that is left while it loads leaves the next one with its data")
    func aPageThatIsLeftLeavesItsData() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        let page = Task { await m.acquire() }
        page.cancel()
        await page.value
        #expect(m.subscribed && m.entries.count == 1)
        await m.acquire()
        await m.release()
        #expect(m.subscribed, "the second page still shows it")
        await m.release()
        #expect(!m.subscribed && fake.subscribeCount == 1 && fake.unsubscribeCount == 1)
    }

    @Test("a page that is closed before its data arrived leaves no subscription behind")
    func aClosedPageLeavesNoSubscription() async throws {
        let (m, fake) = try make()
        let opening = Task { await m.acquire() }
        await until("the page asked for its data") { fake.hasHandler }
        await m.release()
        await opening.value
        #expect(!m.subscribed && fake.subscribeCount == fake.unsubscribeCount)
    }

    @Test("a page that opens while the one before still says goodbye gets the live data")
    func thePageAfterAnotherIsLive() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        let (goodbye, said) = AsyncStream<Void>.makeStream()
        fake.whileUnsubscribing = { for await _ in goodbye { return } }
        await m.acquire()
        let leaving = Task { await m.release() }
        await until("the page before says goodbye") { !fake.hasHandler }
        let coming = Task { await m.acquire() }
        await Task.yield()
        said.yield()
        await leaving.value
        await coming.value
        #expect(m.subscribed && fake.hasHandler, "the log stayed empty until the page was opened again")
        #expect(fake.subscribeCount == 2 && fake.unsubscribeCount == 1)
    }

    @Test("other users are asked for only when the monitor scope is all")
    func otherUsersAreAskedForOnlyWhenTheMonitorScopeIsAll() async throws {
        let (m, fake) = try make()
        await m.acquire()
        #expect(fake.subscriptions.last?.includeOtherUsers == nil)
        #expect(fake.filters.last?.includeOtherUsers == nil)
        await m.release()
        m.includeOtherUsers = { true }
        await m.acquire()
        #expect(fake.subscriptions.last?.includeOtherUsers == true)
        #expect(fake.filters.last?.includeOtherUsers == true)
    }

    @Test("pushed entries and metrics are appended")
    func pushedEntriesAndMetricsAreAppended() async throws {
        let (m, _) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        m.handle(
            try FakeDNS.push(
                1, entries: [try FakeDNS.entry(2), try FakeDNS.entry(3, outcome: "timeout")], previous: 1, metrics: try FakeDNS.snapshot(queries: 20)))
        #expect(m.entries.map(\.sequence) == [1, 2, 3])
        #expect(m.summary?.queryCount == 20)
        #expect(m.samples.count == 1)
        m.handle(try FakeDNS.push(2, entries: [try FakeDNS.entry(3, outcome: "timeout")], previous: 2))
        #expect(m.entries.count == 3, "an entry already shown is not added twice")
    }

    @Test("a gap in the sequence catches up from the service")
    func gapInTheSequenceCatchesUpFromTheService() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3), try FakeDNS.entry(4)])
        m.handle(try FakeDNS.push(5, entries: [try FakeDNS.entry(4)], previous: 3))  // 2 and 3 were lost
        await until("the log catches up from the service") { m.entries.count == 4 }
        #expect(m.entries.map(\.sequence) == [1, 2, 3, 4])
        #expect(fake.filters.last?.afterSequence == 1)
    }

    @Test("pausing freezes the list and resuming reads what was missed")
    func pauseFreezesTheListAndResumeReadsWhatWasMissed() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        await m.setPaused(true)
        m.handle(try FakeDNS.push(1, entries: [try FakeDNS.entry(2)], previous: 1))
        #expect(m.entries.map(\.sequence) == [1], "paused: nothing changes")
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3)])
        await m.setPaused(false)
        #expect(m.entries.map(\.sequence) == [1, 2, 3])
    }

    @Test("clearing hides earlier entries but new ones still arrive")
    func clearHidesEarlierEntriesButNewOnesStillArrive() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1), try FakeDNS.entry(2)])
        await m.acquire()
        m.clear()
        #expect(m.entries.isEmpty)
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3)])
        await m.catchUp()
        #expect(m.entries.map(\.sequence) == [3])
    }

    @Test("clearing also takes away the note about entries lost before")
    func clearForgetsWhatWasLost() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1)])
        await m.acquire()
        fake.lose(2)
        fake.set([try FakeDNS.entry(1), try FakeDNS.entry(4)])
        await m.catchUp()
        #expect(m.missed == 2)
        m.clear()
        #expect(m.missed == 0)
    }

    @Test("the log of a restarted service, numbered from the start again, is listed and followed")
    func logOfARestartedServiceIsListedAndFollowed() async throws {
        let (m, fake) = try make([try FakeDNS.entry(1), try FakeDNS.entry(2), try FakeDNS.entry(3)])
        await m.acquire()
        m.clear()
        m.source = nil
        let after = try FakeDNS.entry(1, second: 100)
        fake.set([after])
        m.source = fake
        await until("the new log is read") { m.subscribed && !m.entries.isEmpty }
        #expect(m.entries.map(\.sequence) == [1], "Clear hid the lookups of the log that is gone")
        await m.setPaused(true)
        fake.set([after, try FakeDNS.entry(2, second: 101)])
        await m.setPaused(false)
        #expect(m.entries.map(\.sequence) == [1, 2], "what came while paused is read from the new log's place")
    }

    @Test("the filters match text, errors and process")
    func filtersMatchTextErrorsAndProcess() async throws {
        let (m, _) = try make([
            try FakeDNS.entry(1, name: "tracker.example.net"), try FakeDNS.entry(2, outcome: "timeout", name: "slow.example.org"),
            try FakeDNS.entry(3, name: "www.example.org", process: "/Applications/Browser.app/Contents/MacOS/Browser")
        ])
        await m.acquire()
        m.errorsOnly = true
        #expect(m.visibleEntries.map(\.sequence) == [2])
        m.errorsOnly = false
        m.filterText = "tracker"
        #expect(m.visibleEntries.map(\.sequence) == [1])
        m.filterText = "browser"
        #expect(m.visibleEntries.map(\.sequence) == [3])
        m.filterText = "TIMEOUT"
        #expect(m.visibleEntries.map(\.sequence) == [2])
        m.filterText = ""
        #expect(m.visibleEntries.count == 3)
    }

    @Test("the subscription lives while any window is open")
    func subscriptionLivesWhileAnyWindowIsOpen() async throws {
        let (m, fake) = try make()
        await m.acquire()
        await m.acquire()
        #expect(fake.subscribeCount == 1)
        await m.release()
        #expect(fake.unsubscribeCount == 0)
        #expect(m.subscribed)
        await m.release()
        #expect(fake.unsubscribeCount == 1)
        #expect(!m.subscribed)
        #expect(!fake.hasHandler)
    }

    @Test("an old service or a missing source is reported")
    func oldServiceOrMissingSourceIsReported() async throws {
        let (m, fake) = try make()
        fake.failure = StoreError.invalid("unavailable")
        await m.acquire()
        #expect(!m.subscribed)
        #expect(m.status.contains("could not be read"))
        let none = DNSDashboardModel()
        await none.acquire()
        #expect(!none.subscribed)
    }

    @Test("the samples are bounded and a stale report is shown")
    func samplesAreBoundedAndStaleIsReported() async throws {
        let (m, _) = try make()
        for i in 0..<(DNSDashboardModel.sampleLimit + 10) {
            var s = try FakeDNS.snapshot(queries: 5)
            s.receivedAt = Date(timeIntervalSince1970: 1_800_000_000 + Double(i))
            m.apply(s)
        }
        #expect(m.samples.count == DNSDashboardModel.sampleLimit)
        m.apply(try FakeDNS.snapshot(queries: 5, stale: true))
        #expect(m.stale)
    }

    @Test("the log is bounded")
    func logIsBounded() async throws {
        let (m, fake) = try make((1...UInt64(DNSDashboardModel.entryLimit + 50)).map { try! FakeDNS.entry($0) })
        _ = fake
        await m.acquire()
        #expect(m.entries.count <= DNSDashboardModel.entryLimit)
        #expect(m.entries.last?.sequence == UInt64(DNSDashboardModel.entryLimit + 50))
    }

    @Test("the demo source works through the model")
    func demoSourceWorksThroughTheModel() async throws {
        let clock = ManualClock()
        let m = DNSDashboardModel(clock: clock)
        m.source = DemoDNSSource(clock: clock)
        await m.acquire()
        #expect(!m.entries.isEmpty)
        #expect(m.cards.count == 3)
        let shown = m.entries.count
        await clock.waitForSleepers()
        clock.advance(by: 1)
        await until("the demo source pushes an entry") { m.entries.count > shown }
        await m.release()
    }
}
