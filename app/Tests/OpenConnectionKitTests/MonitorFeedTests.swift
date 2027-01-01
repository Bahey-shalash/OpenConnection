import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What the feed asks the service for while no view watches, and what it keeps of the answers.
@MainActor struct MonitorFeedTests {
    private let clock = ManualClock(now: Date(timeIntervalSince1970: 1_000_000))
    private let traffic = FakeTraffic()
    private func makeFeed() -> MonitorFeed {
        let model = MonitorScreenModel(clock: clock)
        model.feed.trafficSource = traffic
        // The feed outlives the model here.
        model.feed.readNarrowing = { (.all, "") }
        return model.feed
    }

    @Test("with no view and no speed in the menu bar a poll is one question for the connections, and no charts")
    func aQuietPollIsOneQuestion() async throws {
        let feed = makeFeed()
        feed.showsRate = { false }
        await feed.refresh(background: true)
        #expect(traffic.connectionCalls == 1)
        #expect(traffic.seriesCalls == 0)
        clock.advance(by: 30)
        await feed.refresh(background: true)
        #expect(traffic.connectionCalls == 2)
        #expect(traffic.lastQuery?.seenSince == 999_730, "only what was active since, not the whole range of the pages")
        #expect(traffic.seriesCalls == 0)
    }

    @Test("the speed in the menu bar costs one series, not the connections")
    func theSpeedCostsOneSeries() async {
        let feed = makeFeed()
        await feed.refresh(background: true)
        let calls = traffic.connectionCalls
        clock.advance(by: MonitorFeed.rateInterval)
        await feed.refresh(background: true)
        #expect(traffic.connectionCalls == calls)
        #expect(traffic.seriesCalls == 2)
        #expect(!feed.recent.isEmpty)
    }

    @Test("the charts are of the same users as the list, watched or not", arguments: [MonitorUserScope.own, .all])
    func theChartsAreOfTheSameUsersAsTheList(scope: MonitorUserScope) async {
        let model = MonitorScreenModel(clock: clock)
        let feed = model.feed
        feed.trafficSource = traffic
        feed.readPreferences = {
            var preferences = AppSettings.Monitor()
            preferences.userScope = scope
            return preferences
        }
        await feed.refresh(background: true)
        feed.watch()
        await feed.refresh(background: true)
        #expect(traffic.seriesQueries.count == 4, "the speed, then the range, the speed and the day")
        #expect(traffic.seriesQueries.allSatisfy { $0.includeOtherUsers == traffic.lastQuery?.includeOtherUsers })
        #expect(traffic.lastQuery?.includeOtherUsers == (scope == .all ? true : nil))
    }

    @Test("the menu bar panel counts what the apps moved in its five minutes, not since their connections were opened")
    func thePanelCountsItsFiveMinutes() async throws {
        func rank(_ path: String, bytes: UInt64) throws -> TrafficRank {
            TrafficRank(name: path, totals: try FakeBackend.decode(traffic.totals([], conns: 1, bytesIn: bytes, bytesOut: 1)))
        }
        let model = MonitorScreenModel(clock: clock)
        model.feed.trafficSource = traffic
        // A backup that began days ago and rests, and a page that loads now.
        traffic.rows = [
            try FakeTraffic.row("1", process: "/bin/backup", host: "a.example.com", domain: nil, lastSeen: 999_990, bytesIn: 9_000_000),
            try FakeTraffic.row("2", process: "/bin/browser", host: "b.example.com", domain: nil, lastSeen: 999_995, bytesIn: 5_000)
        ]
        traffic.ranks = [try rank("/bin/browser", bytes: 5_000), try rank("/bin/backup", bytes: 20)]
        await model.refresh()
        #expect(traffic.topQueries.isEmpty, "nothing shows the sums while the panel is closed")
        model.recentApps.isWanted = true
        await model.refresh()
        #expect(traffic.topQueries.map(\.windowSeconds) == [300])
        #expect(model.topApps(now: clock.now()).map(\.title) == ["browser", "backup"])
        #expect(model.topApps(now: clock.now()).map(\.received) == [5_000, 20])
        traffic.ranks = []
        await model.refresh()
        #expect(model.topApps(now: clock.now()).map(\.total) == [0, 0], "both were seen, and moved nothing")
    }

    @Test("a gap between two quiet polls is read in full, so no connection is missed")
    func aGapBetweenTwoPollsIsReadInFull() async {
        let feed = makeFeed()
        await feed.refresh(background: true)
        clock.advance(by: 7200)
        await feed.refresh(background: true)
        #expect(traffic.lastQuery?.seenSince == 1_000_000)
    }

    @Test("a quiet poll hands every connection on and keeps only what the panel shows first")
    func aQuietPollKeepsOnlyWhatThePanelShows() async throws {
        let now: Int64 = 1_000_000
        traffic.rows = try (0..<30).map {
            try FakeTraffic.row("denied\($0)", process: "/usr/bin/curl", host: nil, domain: nil, outcome: .denied, lastSeen: now - 1000 - Int64($0))
        }
        traffic.rows += [
            try FakeTraffic.row("new", process: "/usr/bin/curl", host: nil, domain: nil, lastSeen: now - 299),
            try FakeTraffic.row("old", process: "/usr/bin/curl", host: nil, domain: nil, lastSeen: now - 301)
        ]
        let feed = makeFeed()
        var handed = 0
        feed.onConnections = { handed = $0.count }
        await feed.refresh(background: true)
        #expect(handed == 32)
        #expect(feed.connections.map(\.id) == ["new"] + (0..<20).map { "denied\($0)" })
        // The next poll asks for less. What was blocked last is still there.
        traffic.rows = []
        clock.advance(by: 30)
        await feed.refresh(background: true)
        #expect(feed.connections.map(\.id) == (0..<20).map { "denied\($0)" })
    }

    @Test("a failed quiet poll says so and is tried again")
    func aFailedQuietPollSaysSo() async {
        let feed = makeFeed()
        traffic.failure = StoreError.invalid("away")
        await feed.refresh(background: true)
        #expect(!feed.hasData)
        #expect(feed.status.contains("away"))
        #expect(feed.connectionsReadAt == nil)
        traffic.failure = nil
        await feed.refresh(background: true)
        #expect(feed.hasData)
    }

    private let recognised = SeenProgram.seen("/opt/tool", as: CodeSignatureInfo(identifier: "com.example.tool", teamIdentifier: "ABCDE12345"))

    @Test("how the filter recognised the programs is handed on once for each change")
    func seenProgramsAreHandedOnWhenTheyChange() async {
        traffic.seen = SeenProgramsReply(revision: UUID(), programs: [recognised])
        let model = MonitorScreenModel(clock: clock)
        let feed = model.feed
        feed.trafficSource = traffic
        var handed: [[SeenProgram]] = []
        feed.seenPrograms.onChange = { handed.append($0) }
        for _ in 0..<2 {
            await feed.refresh(background: true)
            await feed.refresh(background: false)
            clock.advance(by: 30)
        }
        #expect(handed == [[recognised]] && traffic.seenQueries.count == 1)
        traffic.seen = SeenProgramsReply(revision: UUID(), programs: [])
        await feed.refresh(background: false)
        #expect(handed == [[recognised], []], "a service that started again has seen nothing yet")
    }

    // macOS drops the connection to a service that is sent a call it does not know.
    @Test("a service without that call is never asked, and the connections are read all the same")
    func anOlderServiceIsNotAskedForSeenPrograms() async {
        let feed = makeFeed()
        for _ in 0..<3 {
            await feed.refresh(background: false)
            clock.advance(by: 30)
        }
        #expect(traffic.seenQueries.isEmpty && feed.hasData)
    }

    @Test("the rows show before the service answers how it recognised the programs")
    func noRowWaitsForSeenPrograms() async throws {
        traffic.rows = [try FakeTraffic.row("a", process: "/opt/tool", host: "a.example", domain: "a.example", lastSeen: 999_990)]
        traffic.seen = SeenProgramsReply(revision: UUID(), programs: [recognised])
        let model = MonitorScreenModel(clock: clock)
        let feed = model.feed
        feed.trafficSource = traffic
        var shown: Int?
        feed.seenPrograms.onChange = { _ in shown = feed.connections.count }
        await feed.refresh(background: false)
        #expect(shown == 1)
    }

    @Test("what one service saw is forgotten with it")
    func seenProgramsGoWithTheirService() async {
        traffic.seen = SeenProgramsReply(revision: UUID(), programs: [recognised])
        let feed = makeFeed()
        var known: [SeenProgram] = []
        feed.seenPrograms.onChange = { known = $0 }
        await feed.refresh(background: false)
        #expect(known == [recognised])
        let next = FakeTraffic()
        next.seen = SeenProgramsReply(revision: UUID(), programs: [])
        feed.trafficSource = next
        #expect(known.isEmpty)
        clock.advance(by: 30)
        await feed.refresh(background: false)
        #expect(next.seenQueries == [nil], "it is asked for all it has")
    }
}
