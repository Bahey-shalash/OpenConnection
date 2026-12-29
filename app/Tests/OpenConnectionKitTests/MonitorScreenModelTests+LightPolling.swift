import Foundation
import Observation
import PortsTestSupport
import Synchronization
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

    @Test("the map on Home gets its places while the Map page shows no map, for the last day")
    func mapOnHomeGetsItsPlaces() async throws {
        let traffic = FakeTraffic()
        traffic.geo = try GeoMapFakes.standard()
        let m = MonitorScreenModel(clock: ManualClock(now: Date(timeIntervalSince1970: 1_000_000)))
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        m.range = .hour
        await m.refresh()
        #expect(m.geo.markers.isEmpty, "no map shows, so none is asked for")
        m.mapOnHome = true
        await m.refresh()
        #expect(!m.geo.markers.isEmpty)
        #expect(traffic.lastGeoQuery?.windowSeconds == 86_400)
    }

    @Test("a poll that brings nothing new changes nothing a view reads")
    func aPollThatBringsNothingNewChangesNothingAViewReads() async throws {
        let traffic = FakeTraffic()
        traffic.geo = try GeoMapFakes.standard()
        let m = MonitorScreenModel(clock: ManualClock(now: Date(timeIntervalSince1970: 1_000_000)))
        m.feed.trafficSource = traffic
        m.geo.source = traffic
        m.geo.visible = true
        m.feed.watch()
        await m.refresh(background: true)
        let changes = ChangeCounter()
        withObservationTracking {
            _ = (m.feed.busy, m.feed.connections, m.feed.daily, m.feed.hasData, m.feed.status, m.feed.statisticsProblem, m.feed.hiddenTraffic)
            _ = (m.feed.chart, m.feed.recent, m.geo.markers, m.geo.status, m.geo.busy, m.geo.selection)
        } onChange: {
            changes.add()
        }
        traffic.lastQuery = nil
        await m.refresh(background: true)
        #expect(traffic.lastQuery != nil, "the poll did fetch")
        #expect(changes.count == 0, "equal numbers must not lay the monitor and its map out again")
        await m.refresh()
        #expect(changes.count == 1, "a refresh the user asked for shows as busy")
    }
}

/// Counts observation callbacks, which arrive off the main actor's isolation.
private final class ChangeCounter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}
