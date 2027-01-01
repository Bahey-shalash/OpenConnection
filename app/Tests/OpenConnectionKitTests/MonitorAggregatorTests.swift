import Foundation
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// The Monitor's Incoming and Outgoing filters and the "Include local network" switch.
@MainActor struct MonitorAggregatorTests {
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
    @Test("rows without a direction pass neither direction filter")
    func rowsWithoutADirectionPassNeitherDirectionFilter() {
        let rows = [
            connection("in", address: "203.0.113.1", direction: .incoming), connection("out", address: "203.0.113.2", direction: .outgoing),
            connection("none", address: "203.0.113.3", direction: nil)
        ]
        #expect(ids(rows, filter: .incoming) == ["in"])
        #expect(ids(rows, filter: .outgoing) == ["out"])
        #expect(ids(rows, filter: .all) == ["in", "out", "none"])
    }

    /// BUG-MDL-06: with the switch off every range a "Local Network" rule matches is hidden, not four prefixes, and so are loopback
    /// and the broadcast address. `fc00::/8` and `224.1.0.0` are outside the engine's set (BUG-SVC-04), so they stay.
    @Test("with Include local network off every local range is hidden")
    func includeLocalNetworkOffHidesEveryLocalRange() {
        let local = [
            "127.0.0.1", "10.1.2.3", "172.16.0.9", "172.31.255.1", "192.168.1.5", "169.254.10.10", "224.0.0.251", "255.255.255.255", "::1", "fe80::1",
            "fd12:3456::1", "ff02::fb", "::ffff:192.168.1.5"
        ]
        let remote = [
            "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "100.64.0.1", "2606:4700::1111", "11.0.0.1", "::ffff:8.8.8.8", "fc00::1",
            "224.1.0.1"
        ]
        let rows = (local + remote).enumerated().map { connection("c\($0.offset)", address: $0.element) }
        #expect(ids(rows, includeLocal: true).count == rows.count)
        let shown = Set(ids(rows, includeLocal: false))
        #expect(shown == Set(rows.dropFirst(local.count).map(\.id)))
    }

    /// The user's own ranges are hidden too, and so is anything the service located as local.
    @Test("additional ranges and the service's location kind are honoured")
    func additionalRangesAndTheServiceLocationKindAreHonoured() {
        let rows = [
            connection("mine", address: "203.0.113.9"), connection("outside", address: "198.51.100.9"),
            connection("tagged", address: "198.51.100.77", location: TrafficLocation(kind: .localNetwork)),
            connection("v6", address: "2001:db8:1::5")
        ]
        #expect(ids(rows, includeLocal: false, extra: ["203.0.113.0/24", " 2001:db8:1::/48 ", "not a range"]) == ["outside"])
        #expect(ids(rows, includeLocal: false, extra: []) == ["mine", "outside", "v6"])
        #expect(ids(rows, includeLocal: false, extra: ["203.0.113.9"]) == ["outside", "v6"], "a bare address is a single host")
    }

    /// An additional range written as an inclusive address range counts, because the monitor asks `LocalNetwork`, which reads what the engine reads.
    @Test("an additional address range is honoured as the engine reads it")
    func additionalAddressRangeIsHonouredAsTheEngineReadsIt() {
        let rows = [connection("inside", address: "203.0.113.5"), connection("outside", address: "203.0.113.10")]
        #expect(ids(rows, includeLocal: false, extra: ["203.0.113.1 - 203.0.113.9"]) == ["outside"])
    }

    @Test(
        "the series of each range has about a hundred points or so",
        arguments: [
            (MonitorRange.fiveMinutes, Int64(300), Int64(10)), (.hour, 3_600, 60), (.day, 86_400, 600), (.week, 604_800, 3_600),
            (.month, 2_592_000, 21_600), (.year, 31_536_000, 259_200), (.all, 315_360_000, 2_592_000)
        ])
    func seriesOfEachRangeHasAboutAHundredPointsOrSo(range: MonitorRange, span: Int64, step: Int64) {
        let q = MonitorAggregator.seriesQuery(range: range, now: now)
        #expect(q.to == 1_800_000_000, "\(range)")
        #expect(q.to - q.from == span, "\(range)")
        #expect(q.step == step, "\(range)")
        #expect(q.dimension == .all)
        #expect((30...200).contains(span / step), "\(range): \(span / step) points")
    }

    @Test("the legacy chart reads the day tier for every range from a day")
    func legacyChartReadsTheDayTierForEveryRangeFromADay() {
        let snapshot = Self.snapshot(now: now)
        #expect(MonitorAggregator.chart(snapshot, range: .hour, now: now).count == 1)
        for range in [MonitorRange.day, .week, .month, .year, .all] {
            #expect(MonitorAggregator.chart(snapshot, range: range, now: now).map(\.sent) == [7], "\(range)")
        }
    }

    private static func snapshot(now: Date) -> UserHistorySnapshot {
        func bucket(_ tier: String, sent: UInt64) -> [String: Any] {
            ["tierID": tier, "start": ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)), "traffic": ["sent": sent, "received": 0]]
        }
        let zero: [String: Any] = ["sent": 0, "received": 0]
        let object: [String: Any] = [
            "userID": 501, "totalTraffic": zero, "hiddenTraffic": zero, "connectionsOpened": 0, "hiddenConnections": 0, "connections": [] as [Any],
            "timeline": [bucket("hour", sent: 3), bucket("day", sent: 7)], "hiddenTimeline": [] as [Any]
        ]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try! decoder.decode(UserHistorySnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

/// The lists call a part of macOS by what it does, "Background Downloads" for `nsurlsessiond`, and their search fields have to know that name.
@MainActor struct PlainNameSearchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let path = "/usr/libexec/nsurlsessiond"

    @Test("the Map, History and the DNS log find a part of macOS by the name they show for it")
    func searchFindsAPartOfMacOSByItsShownName() async throws {
        let connection = MonitorConnection(id: "1", processPath: path, remoteAddress: "203.0.113.1", firstSeen: now)
        let found = MonitorAggregator.visible([connection], filter: .all, search: "background down", range: .all, now: now)
        #expect(found.map(\.id) == ["1"])

        var state = DestinationsScreenState()
        state.search = "background down"
        let record = DestinationRecord(key: "k", processPath: path, destination: "example.com", firstSeen: now, lastSeen: now)
        #expect(state.visible(state.rows(of: [record]), now: now).count == 1)

        let fake = try FakeDNS()
        var entry = try FakeDNS.entry(1)
        entry.process = path
        fake.set([entry])
        let dns = DNSDashboardModel()
        dns.source = fake
        await dns.acquire()
        dns.filterText = "background down"
        #expect(dns.visibleEntries.map(\.sequence) == [1])
        dns.filterText = "iCloud Drive"
        #expect(dns.visibleEntries.isEmpty)
        await dns.release()
    }
}

/// "Show Rules" on a row of the Map searches the rules for the row.
@MainActor struct MonitorRowRulesSearchTests {
    @Test("the rules of an app that goes online through a helper are searched by the app, not by the row's words")
    func aHelperRowSearchesTheRulesByTheApp() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let c = MonitorConnection(id: "1", processPath: "/usr/local/bin/editor", remoteAddress: "203.0.113.1", firstSeen: now, via: "/usr/bin/ssh")
        let app = try #require(MonitorAggregator.rows([c], hierarchy: .process).first)
        let helper = try #require(app.children?.first)
        #expect(helper.title != "editor")
        #expect(helper.rulesSearch == "editor")
        #expect(app.rulesSearch == "editor")
        let site = try #require(MonitorAggregator.rows([c], hierarchy: .domain).first)
        #expect(site.rulesSearch == site.title)
    }
}

/// Two programs of one name are two rows that read alike.
@MainActor struct SameNameRowOrderTests {
    @Test("programs of one name keep their places when one passes the other in traffic", arguments: [MonitorSort.name, .connections, .denied])
    func sameNamesKeepTheirPlaces(sort: MonitorSort) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func order(_ first: UInt64, _ second: UInt64) -> [String] {
            var a = MonitorConnection(id: "a", processPath: "/opt/one/node", remoteAddress: "203.0.113.1", firstSeen: now)
            var b = MonitorConnection(id: "b", processPath: "/opt/two/node", remoteAddress: "203.0.113.2", firstSeen: now)
            a.sent = first
            b.sent = second
            return MonitorAggregator.sorted(MonitorAggregator.rows([a, b], hierarchy: .process), by: sort).map(\.id)
        }
        #expect(order(10, 20) == order(20, 10))
    }
}
