import PortsTestSupport
import XCTest
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// The Monitor's Incoming and Outgoing filters and the "Include local network" switch.
@MainActor final class MonitorAggregatorFilterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func connection(_ id: String, address: String, direction: MonitorConnection.Direction? = .outgoing, location: TrafficLocation? = nil)
        -> MonitorConnection
    {
        var c = MonitorConnection(id: id, processPath: "/bin/x", remoteAddress: address, direction: direction, firstSeen: now)
        c.location = location
        return c
    }
    private func ids(_ all: [MonitorConnection], filter: MonitorFilter = .all, includeLocal: Bool = true, extra: [String] = []) -> [String] {
        MonitorAggregator.visible(all, filter: filter, search: "", range: .all, includeLocal: includeLocal, additionalLocalRanges: extra, now: now).map(\.id)
    }

    /// BUG-MDL-05: a row with no direction (every service row) is neither incoming nor outgoing.
    func testRowsWithoutADirectionPassNeitherDirectionFilter() {
        let rows = [
            connection("in", address: "203.0.113.1", direction: .incoming), connection("out", address: "203.0.113.2", direction: .outgoing),
            connection("none", address: "203.0.113.3", direction: nil)
        ]
        XCTAssertEqual(ids(rows, filter: .incoming), ["in"])
        XCTAssertEqual(ids(rows, filter: .outgoing), ["out"])
        XCTAssertEqual(ids(rows, filter: .all), ["in", "out", "none"])
    }

    func testTheDirectionFiltersAreOfferedOnlyWhenARowHasADirection() async throws {
        let model = MonitorScreenModel()
        let traffic = FakeTraffic()
        traffic.rows = [try FakeTraffic.row("a", process: "/bin/a", host: nil, domain: nil, lastSeen: Int64(now.timeIntervalSince1970))]
        model.feed.trafficSource = traffic
        model.feed.clock = ManualClock(now: now)
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        model.feed.readPreferences = { prefs }
        await model.refresh()
        XCTAssertEqual(model.availableFilters, [.all, .allowed, .denied], "service rows carry no direction")
        model.feed.source = nil
        let local = MonitorScreenModel()
        XCTAssertEqual(local.availableFilters.count, 3)
    }

    /// BUG-MDL-06: with the switch off every range a "Local Network" rule matches is hidden, not four prefixes, and so are loopback
    /// and the broadcast address. `fc00::/8` and `224.1.0.0` are outside the engine's set (BUG-SVC-04), so they stay.
    func testIncludeLocalNetworkOffHidesEveryLocalRange() {
        let local = [
            "127.0.0.1", "10.1.2.3", "172.16.0.9", "172.31.255.1", "192.168.1.5", "169.254.10.10", "224.0.0.251", "255.255.255.255", "::1", "fe80::1",
            "fd12:3456::1", "ff02::fb", "::ffff:192.168.1.5"
        ]
        let remote = [
            "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "100.64.0.1", "2606:4700::1111", "11.0.0.1", "::ffff:8.8.8.8", "fc00::1",
            "224.1.0.1"
        ]
        let rows = (local + remote).enumerated().map { connection("c\($0.offset)", address: $0.element) }
        XCTAssertEqual(ids(rows, includeLocal: true).count, rows.count)
        let shown = Set(ids(rows, includeLocal: false))
        XCTAssertEqual(shown, Set(rows.dropFirst(local.count).map(\.id)))
    }

    /// The user's own ranges are hidden too, and so is anything the service located as local.
    func testAdditionalRangesAndTheServiceLocationKindAreHonoured() {
        let rows = [
            connection("mine", address: "203.0.113.9"), connection("outside", address: "198.51.100.9"),
            connection("tagged", address: "198.51.100.77", location: TrafficLocation(kind: .localNetwork)),
            connection("v6", address: "2001:db8:1::5")
        ]
        XCTAssertEqual(ids(rows, includeLocal: false, extra: ["203.0.113.0/24", " 2001:db8:1::/48 ", "not a range"]), ["outside"])
        XCTAssertEqual(ids(rows, includeLocal: false, extra: []), ["mine", "outside", "v6"])
        XCTAssertEqual(ids(rows, includeLocal: false, extra: ["203.0.113.9"]), ["outside", "v6"], "a bare address is a single host")
    }

    /// An additional range written as an inclusive address range counts, because the monitor asks `LocalNetwork`, which reads what the engine reads.
    func testAnAdditionalAddressRangeIsHonouredAsTheEngineReadsIt() {
        let rows = [connection("inside", address: "203.0.113.5"), connection("outside", address: "203.0.113.10")]
        XCTAssertEqual(ids(rows, includeLocal: false, extra: ["203.0.113.1 - 203.0.113.9"]), ["outside"])
    }
}
