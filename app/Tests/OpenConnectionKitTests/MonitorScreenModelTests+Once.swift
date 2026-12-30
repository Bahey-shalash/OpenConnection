import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// An open window costs nothing while nothing happens: a poll with the same numbers changes nothing that a view reads, and a list is made
/// once per change however many views ask for it.
extension MonitorScreenModelTests {
    private func open() async throws -> (model: MonitorScreenModel, traffic: FakeTraffic, clock: ManualClock) {
        let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
        let traffic = FakeTraffic()
        traffic.alignsSeries = true
        traffic.geo = try GeoMapFakes.standard()
        traffic.rows = try (0..<20).map {
            try FakeTraffic.row(
                "c\($0)", process: "/bin/p\($0 % 4)", host: "h\($0).example.com", domain: "example.com", lastSeen: 1_799_999_900 - Int64($0), bytesIn: 10)
        }
        let model = MonitorScreenModel(clock: clock)
        model.feed.trafficSource = traffic
        model.geo.source = traffic
        model.geo.visible = true
        model.feed.watch()
        await model.refresh(background: true)
        return (model, traffic, clock)
    }
    private func readAll(_ m: MonitorScreenModel) {
        _ = (m.rows, m.records, m.chart, m.totals, m.privateRelayCount, m.availableFilters, m.summaryFacts.domains)
        _ = (m.geo.markers, m.geo.placed, m.geo.unplaced, m.geo.maximumBytes, m.geo.caption, m.feed.status, m.feed.statusIsRoutine, m.feed.daily)
        _ = (m.feed.connections, m.feed.moment, m.feed.hasData, m.feed.busy)
    }

    @Test("a poll with the same numbers a little later changes nothing the Map page reads")
    func samePollChangesNothing() async throws {
        let (model, traffic, clock) = try await open()
        let calls = Calls.ofChange { readAll(model) }
        clock.advance(by: 5)
        traffic.lastQuery = nil
        await model.refresh(background: true)
        #expect(traffic.lastQuery != nil, "the poll did fetch")
        #expect(calls.count == 0)
        traffic.rows[0] = try FakeTraffic.row("new", process: "/bin/p0", host: nil, domain: nil, lastSeen: 1_800_000_004)
        await model.refresh(background: true)
        #expect(calls.count > 0, "something new does reach the page")
        #expect(model.records.contains { $0.id == "new" })
    }

    @Test("each list is made once per change, however often it is read")
    func listsAreMadeOncePerChange() async throws {
        let (model, traffic, _) = try await open()
        for _ in 0..<5 { readAll(model) }
        #expect(model.timesWorkedOut.inRange == 1 && model.timesWorkedOut.records == 1 && model.timesWorkedOut.rows == 1 && model.timesWorkedOut.facts == 1)
        #expect(model.geo.timesWorkedOut == 1)
        await model.refresh(background: true)
        for _ in 0..<5 { readAll(model) }
        #expect(model.timesWorkedOut.rows == 1 && model.geo.timesWorkedOut == 1, "the same numbers are no change")
        traffic.rows.removeLast()
        await model.refresh(background: true)
        for _ in 0..<5 { readAll(model) }
        #expect(model.timesWorkedOut.rows == 2 && model.timesWorkedOut.records == 2)
        #expect(model.records.count == 19)
    }

    @Test("lists follow the search, the filter and the places picked")
    func listsFollowWhatThePersonChose() async throws {
        let (model, _, _) = try await open()
        #expect(model.records.count == 20)
        let calls = Calls.ofChange { _ = model.records }
        model.search = "h1.example"
        #expect(calls.count > 0)
        #expect(model.records.map(\.id) == ["c1"] && model.rows.count == 1)
        model.search = ""
        model.toggleFilter(.denied)
        #expect(model.records.isEmpty && model.rows.isEmpty)
        model.toggleFilter(.denied)
        model.geo.toggle("DE||Berlin")
        #expect(model.records.isEmpty, "none of these connections has a place")
        model.geo.clearSelection()
        #expect(model.records.count == 20)
    }

    @Test("a list limited to a time range still lets go of what has become too old")
    func listsStillGrowOld() async throws {
        let (model, _, clock) = try await open()
        #expect(model.records.count == 20)
        clock.advance(by: 3_600 - 95)
        await model.refresh(background: true)
        #expect(model.records.isEmpty, "the range is one hour")
    }
}
