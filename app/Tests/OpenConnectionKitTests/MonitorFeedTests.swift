import Foundation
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
}
