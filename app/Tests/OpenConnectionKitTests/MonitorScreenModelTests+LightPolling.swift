import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// 24/7 cost: the background poll fetches connections only every 30 s while no view shows them, and at full rate while one does.
extension MonitorScreenModelTests {
    @Test("background polls stay light until a view watches")
    func backgroundPollsStayLightUntilAViewWatches() async {
        let traffic = FakeTraffic()
        let m = MonitorScreenModel()
        m.feed.trafficSource = traffic
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_000_000))
        m.feed.clock = clock
        await m.refresh(background: true)
        #expect(traffic.lastQuery != nil, "the first poll is full")
        traffic.lastQuery = nil
        clock.advance(by: 5)
        await m.refresh(background: true)
        #expect(traffic.lastQuery == nil, "while nothing watches, a poll inside 30 s skips the connection list")
        clock.advance(by: 30)
        await m.refresh(background: true)
        #expect(traffic.lastQuery != nil, "after 30 s the list is fetched again (destinations log, denied counts)")
        traffic.lastQuery = nil
        m.feed.watch()
        clock.advance(by: 1)
        await m.refresh(background: true)
        #expect(traffic.lastQuery != nil, "a watching view gets every poll")
        m.feed.unwatch()
        traffic.lastQuery = nil
        clock.advance(by: 1)
        await m.refresh()
        #expect(traffic.lastQuery != nil, "an explicit refresh is always full")
    }
}
