import PortsTestSupport
import XCTest
import TrafficStats
import PolicyCore
import PolicyService
@testable import OpenConnectionKit
import PolicyWire

/// The monitor's list as in the reference: program › "App via helper" › domain › host, rules from via rows naming the helper,
/// per-row activity over the range, Private Relay connections and a My Location set by hand.
@MainActor final class MonitorTreeTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    private let codium = "/Applications/VSCodium.app/Contents/MacOS/Electron", ssh = "/usr/bin/ssh"
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func c(_ id: String, host: String, via: String? = nil, sent: UInt64 = 10, from: TimeInterval = 0, to: TimeInterval = 0) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: codium, host: host, remoteAddress: "192.0.2.1", firstSeen: t0.addingTimeInterval(from), lastSeen: t0.addingTimeInterval(to),
            sent: sent, via: via)
    }

    func testHelperConnectionsSitUnderAViaRowAndHostsUnderTheirDomain() {
        let rows = MonitorAggregator.rows(
            [c("1", host: "open-vsx.org"), c("2", host: "vcs.example.edu", via: ssh), c("3", host: "git.example.edu", via: ssh)], hierarchy: .process)
        XCTAssertEqual(rows.map(\.title), ["Electron"])
        let children = rows[0].children ?? []
        let via = children.first { $0.title == "Electron via ssh" }
        XCTAssertEqual(via?.via, ssh)
        XCTAssertEqual(via?.subtitle, codium, "the app's icon")
        XCTAssertEqual(via?.connections, 2)
        XCTAssertEqual(via?.children?.map(\.title), ["example.edu"])
        XCTAssertEqual(Set(via?.children?.first?.children?.map(\.title) ?? []), ["vcs.example.edu", "git.example.edu"], "a domain opens to its hosts")
        XCTAssertEqual(via?.children?.first?.children?.first?.via, ssh, "rows under a via row keep the helper")
        let direct = children.first { $0.title == "open-vsx.org" }
        XCTAssertNil(direct?.via)
        XCTAssertNil(direct?.children, "a domain reached under its own name has no host rows")
        XCTAssertEqual(Set(children.map(\.id)).count, children.count)
    }

    func testDomainGroupingNamesTheHelperOnTheProgramRow() {
        let rows = MonitorAggregator.rows([c("1", host: "vcs.example.edu", via: ssh)], hierarchy: .domain)
        XCTAssertEqual(rows.first?.children?.map(\.title), ["Electron via ssh"])
    }

    func testRuleFromAViaRowCoversOnlyThatHelper() throws {
        let v = TemporaryVerdicts(store: makeStore())
        let r = try v.rule(
            action: .deny, connections: [c("2", host: "vcs.example.edu", via: ssh)], level: .domain, title: "example.edu", via: ssh, duration: .permanent)
        XCTAssertEqual(r.process?.path, codium)
        XCTAssertEqual(r.helper?.path, ssh)
        XCTAssertEqual(r.destination?.value, "example.edu")
        let plain = try v.rule(action: .deny, connections: [c("1", host: "open-vsx.org")], level: .process, title: "Electron", duration: .permanent)
        XCTAssertNil(plain.helper)
    }

    func testActivityIsSpreadOverTheTimeEachConnectionWasOpen() {
        let window = ActivityWindow(start: t0, end: t0.addingTimeInterval(120), count: 12)  // 10 s buckets
        let rows = MonitorAggregator.rows(
            [c("1", host: "a.example", sent: 100, from: 0, to: 49.999), c("2", host: "a.example", sent: 7, from: 115, to: 115)], hierarchy: .process,
            window: window)
        let sent = rows[0].activitySent
        XCTAssertEqual(sent.count, 12)
        XCTAssertEqual(Array(sent[0..<5]), [20, 20, 20, 20, 20])
        XCTAssertEqual(sent[5], 0)
        XCTAssertEqual(sent[11], 7)
        XCTAssertEqual(sent.reduce(0, +), rows[0].sent)
    }

    func testPrivateRelayIngressIsRecognised() {
        XCTAssertTrue(PrivateRelay.isIngress("mask.icloud.com"))
        XCTAssertTrue(PrivateRelay.isIngress("MASK-H2.icloud.com."))
        XCTAssertTrue(c("1", host: "mask-api.icloud.com").throughPrivateRelay)
        XCTAssertFalse(PrivateRelay.isIngress("notmask.icloud.com"))
        XCTAssertFalse(PrivateRelay.isIngress("icloud.com"))
        let m = MonitorScreenModel()
        m.feed.clock = ManualClock(now: self.t0)
        XCTAssertEqual(m.privateRelayCount, 0)
    }

    func testMyLocationSetByHandIsKeptAndBadValuesAreDropped() throws {
        var settings = AppSettings.Monitor()
        settings.myLocation = .init(latitude: 46.52, longitude: 6.57, name: "Lausanne")
        let back = try JSONDecoder().decode(AppSettings.Monitor.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.myLocation?.name, "Lausanne")
        let bad = try JSONDecoder().decode(AppSettings.Monitor.self, from: Data(#"{"myLocation":{"latitude":123,"longitude":0,"name":"x"}}"#.utf8))
        XCTAssertNil(bad.myLocation)
        XCTAssertNil(try JSONDecoder().decode(AppSettings.Monitor.self, from: Data("{}".utf8)).myLocation)
    }

    func testTrafficRowsCarryTheHelperExceptWhenItIsTheApp() throws {
        func row(via: String) throws -> TrafficConnectionRow {
            try JSONDecoder().decode(
                TrafficConnectionRow.self,
                from: Data(
                    (#"{"connectionID":"x","process":"\#(codium)","remotePort":22,"outcome":"allowed","firstSeen":0,"lastSeen":0,"#
                        + #""bytesIn":0,"bytesOut":0,"via":"\#(via)"}"#)
                        .utf8))
        }
        XCTAssertEqual(MonitorConnection(traffic: try row(via: ssh)).via, ssh)
        XCTAssertNil(MonitorConnection(traffic: try row(via: codium)).via)
    }
}
