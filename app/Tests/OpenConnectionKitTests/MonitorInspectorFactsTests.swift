import PolicyCore
import PolicyWire
import TrafficStats
import XCTest
@testable import OpenConnectionKit

/// What the monitor's inspectors and log work out, moved out of the monitor view.
@MainActor final class MonitorInspectorFactsTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func c(
        _ id: String, process: String = "/usr/bin/curl", host: String? = "a.example.com", address: String = "192.0.2.1", port: UInt16? = 443,
        outcome: MonitorOutcome = .allowed, rule: String? = nil, direction: MonitorConnection.Direction? = .outgoing, at offset: TimeInterval = 0
    ) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: process, host: host, remoteAddress: address, remotePort: port, outcome: outcome, ruleID: rule, direction: direction,
            firstSeen: t0, lastSeen: t0.addingTimeInterval(offset))
    }

    func testTheSummaryCountsProcessesUnconfirmedAndIncoming() {
        let facts = MonitorSummaryFacts(records: [
            c("1"), c("2", process: "/usr/bin/ssh", outcome: .unknown), c("3", process: "/usr/bin/ssh", outcome: .unknown, direction: .incoming),
            c("4", process: "/bin/a"), c("5", process: "/bin/b")
        ])
        XCTAssertEqual(facts.processes, 4)
        XCTAssertEqual(facts.unconfirmed, 2)
        XCTAssertEqual(facts.incoming, 1)
        XCTAssertEqual(facts.topProcesses.count, 3, "the top lists stop at three")
        XCTAssertEqual(facts.domains, 1)
        XCTAssertEqual(facts.topDomains.count, 1)
    }

    private func marker(_ id: String, connections: Int = 1, bytesIn: UInt64 = 1, bytesOut: UInt64 = 2, location: TrafficLocation = .unknown) -> GeoMarker {
        GeoMarker(
            id: id, location: location, title: "place-" + id, connections: connections, active: 0, allowed: 0, denied: 0, bytesIn: bytesIn, bytesOut: bytesOut,
            lastSeen: t0)
    }
    func testThePlaceInspectorAddsUpTheChosenPlaces() {
        let facts = MonitorPlaceFacts(
            markers: [marker("a", connections: 2), marker("b", connections: 3), marker("c", connections: 100)], selection: ["a", "b"],
            records: (0..<7).map { c("\($0)", process: "/bin/p\($0)") })
        XCTAssertEqual(facts.chosen.map(\.id), ["a", "b"])
        XCTAssertEqual(facts.connections, 5)
        XCTAssertEqual(facts.sent, 4)
        XCTAssertEqual(facts.received, 2)
        XCTAssertEqual(facts.topProcesses.count, 5)
        XCTAssertEqual(facts.title, "2 " + tr("places"))
        XCTAssertFalse(facts.isLocalNetwork)
    }
    func testOnePlaceIsTitledByItsNameAndTheLocalNetworkIsMarked() {
        let facts = MonitorPlaceFacts(markers: [marker("a", location: .local)], selection: ["a"], records: [])
        XCTAssertEqual(facts.title, "place-a")
        XCTAssertTrue(facts.isLocalNetwork)
    }

    private func row(level: MonitorLevel = .host, subtitle: String? = nil, via: String? = nil) -> MonitorRow {
        var r = MonitorRow(id: "r", level: level, title: "row")
        r.subtitle = subtitle
        r.via = via
        return r
    }
    func testTheProgramIsTheOneAllConnectionsShareElseTheProcessRowsOwn() {
        XCTAssertEqual(MonitorRowFacts(row: row(), records: [c("1"), c("2")]).processPath, "/usr/bin/curl")
        XCTAssertNil(MonitorRowFacts(row: row(), records: [c("1"), c("2", process: "/bin/b")]).processPath)
        XCTAssertEqual(MonitorRowFacts(row: row(level: .process, subtitle: "/Apps/A"), records: [c("1"), c("2", process: "/bin/b")]).processPath, "/Apps/A")
    }
    func testTheSignatureIsOfTheHelperWhenTheRowHasOne() {
        XCTAssertEqual(MonitorRowFacts(row: row(), records: [c("1")]).signedPath, "/usr/bin/curl")
        XCTAssertEqual(MonitorRowFacts(row: row(via: "/usr/bin/ssh"), records: [c("1")]).signedPath, "/usr/bin/ssh")
    }
    func testAddressesAndPortsAreSortedDistinctAndCutOff() {
        let many = (1...8).map { c("\($0)", address: "192.0.2.\($0)", port: UInt16(1000 + $0)) } + [c("9", address: "192.0.2.1", port: nil)]
        let facts = MonitorRowFacts(row: row(), records: many)
        XCTAssertEqual(facts.addresses.count, 8)
        XCTAssertTrue(facts.addressText.hasSuffix("\n…"))
        XCTAssertEqual(facts.addressText.split(separator: "\n").count, 7, "six addresses and the mark")
        XCTAssertEqual(facts.ports.first, 1001)
        XCTAssertEqual(MonitorRowFacts(row: row(), records: [c("1")]).addressText, "192.0.2.1")
        let manyPorts = (1...14).map { c("\($0)", port: UInt16($0)) }
        XCTAssertEqual(MonitorRowFacts(row: row(), records: manyPorts).portText.split(separator: ",").count, 12)
    }
    func testOnlyTheFirstConnectionsListAndTheRestPointAtTheLog() {
        XCTAssertEqual(MonitorRowFacts(row: row(), records: (0..<60).map { c("\($0)") }).shown.count, 50)
    }
    func testPlacesAreBusiestFirstThenByName() {
        var berlin = c("1")
        berlin.location = TrafficLocation(kind: .located, countryCode: "DE", city: "Berlin", latitude: 52, longitude: 13)
        var paris = c("2")
        paris.location = TrafficLocation(kind: .located, countryCode: "FR", city: "Paris", latitude: 48, longitude: 2)
        var rome = c("3")
        rome.location = TrafficLocation(kind: .located, countryCode: "IT", city: "Rome", latitude: 41, longitude: 12)
        let facts = MonitorRowFacts(row: row(), records: [paris, rome, rome, berlin, c("4")])
        XCTAssertEqual(facts.places.map(\.count), [2, 1, 1])
        XCTAssertEqual(facts.places.first?.name, GeoMapModel.caption(for: rome.location))
        XCTAssertEqual(facts.places[1].name, GeoMapModel.caption(for: berlin.location), "ties by name")
    }
    func testRulesAreTheDecidingOnesAndThoseWrittenForTheProgramThenTheMissing() {
        var byPath = Rule(id: "path", action: .allow)
        byPath.process = IdentityPattern(path: "/usr/bin/curl")
        var withHelper = Rule(id: "helper", action: .deny)
        withHelper.process = IdentityPattern(path: "/usr/bin/curl")
        withHelper.helper = IdentityPattern(path: "/usr/bin/other")
        let deciding = Rule(id: "decider", action: .deny)
        let unrelated = Rule(id: "unrelated", action: .deny)
        let records = [c("1", rule: "decider"), c("2", rule: "gone")]
        let plain = MonitorRowFacts(row: row(), records: records).rules(from: [byPath, withHelper, deciding, unrelated])
        XCTAssertEqual(plain.rules.map(\.id), ["path", "helper", "decider"])
        XCTAssertEqual(plain.missing, ["gone"])
        let via = MonitorRowFacts(row: row(via: "/usr/bin/ssh"), records: records).rules(from: [byPath, withHelper, deciding])
        XCTAssertEqual(via.rules.map(\.id), ["path", "decider"], "a helper rule for another helper is not this row's")
    }
    func testTheOutcomeOfARowIsUniformOrMixed() {
        var r = row()
        XCTAssertNil(r.uniformOutcome)
        r.allowed = 2
        XCTAssertEqual(r.uniformOutcome, true)
        r.denied = 1
        XCTAssertNil(r.uniformOutcome)
        r.allowed = 0
        XCTAssertEqual(r.uniformOutcome, false)
    }
    func testTheLogGroupsNeighboursByDayAndCountsDomains() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = MonitorLog.days([c("1", at: 90_000), c("2", at: 89_000), c("3", at: 0)], calendar: calendar)
        XCTAssertEqual(days.map { $0.items.map(\.id) }, [["1", "2"], ["3"]])
        XCTAssertEqual(MonitorLog.domainCount([c("1"), c("2", host: "b.example.com"), c("3", host: "example.org")]), 2)
    }
    func testTodayAndYesterdayHaveNames() {
        XCTAssertEqual(MonitorLog.dayTitle(Date()), tr("Today"))
        XCTAssertEqual(MonitorLog.dayTitle(Date().addingTimeInterval(-86_400)), tr("Yesterday"))
        XCTAssertFalse(MonitorLog.dayTitle(t0).isEmpty)
    }
}
