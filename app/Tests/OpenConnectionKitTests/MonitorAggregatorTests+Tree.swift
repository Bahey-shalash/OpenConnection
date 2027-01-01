import Foundation
import PolicyCore
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// The monitor's list as in the reference: program › "App via helper" › domain › host, and per-row activity over the range.
extension MonitorAggregatorTests {
    private var codium: String { "/Applications/VSCodium.app/Contents/MacOS/Electron" }
    private var ssh: String { "/usr/bin/ssh" }
    private var treeStart: Date { Date(timeIntervalSince1970: 1_000_000) }
    private func c(_ id: String, host: String, via: String? = nil, sent: UInt64 = 10, from: TimeInterval = 0, to: TimeInterval = 0) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: codium, host: host, remoteAddress: "192.0.2.1", firstSeen: treeStart.addingTimeInterval(from),
            lastSeen: treeStart.addingTimeInterval(to), sent: sent, via: via)
    }

    @Test("helper connections sit under a via row and hosts under their domain", .publicSuffixList)
    func helperConnectionsSitUnderAViaRowAndHostsUnderTheirDomain() {
        let rows = MonitorAggregator.rows(
            [c("1", host: "open-vsx.org"), c("2", host: "vcs.example.edu", via: ssh), c("3", host: "git.example.edu", via: ssh)], hierarchy: .process)
        #expect(rows.map(\.title) == ["Electron"])
        let children = rows[0].children ?? []
        let via = children.first { $0.title == "Electron via ssh" }
        #expect(via?.via == ssh)
        #expect(via?.subtitle == codium, "the app's icon")
        #expect(via?.connections == 2)
        #expect(via?.children?.map(\.title) == ["example.edu"])
        let hosts = Set(via?.children?.first?.children?.map(\.title) ?? [])
        #expect(hosts == ["vcs.example.edu", "git.example.edu"], "a domain opens to its hosts")
        #expect(via?.children?.first?.children?.first?.via == ssh, "rows under a via row keep the helper")
        let direct = children.first { $0.title == "open-vsx.org" }
        #expect(direct?.via == nil)
        #expect(direct?.children == nil, "a domain reached under its own name has no host rows")
        #expect(Set(children.map(\.id)).count == children.count)
    }

    @Test("domain grouping names the helper on the program row", .publicSuffixList)
    func domainGroupingNamesTheHelperOnTheProgramRow() {
        let rows = MonitorAggregator.rows([c("1", host: "vcs.example.edu", via: ssh)], hierarchy: .domain)
        #expect(rows.first?.children?.map(\.title) == ["Electron via ssh"])
    }

    @Test("activity is spread over the time each connection was open", .publicSuffixList)
    func activityIsSpreadOverTheTimeEachConnectionWasOpen() {
        let window = ActivityWindow(start: treeStart, end: treeStart.addingTimeInterval(120), count: 12)  // 10 s buckets
        let rows = MonitorAggregator.rows(
            [c("1", host: "a.example", sent: 100, from: 0, to: 49.999), c("2", host: "a.example", sent: 7, from: 115, to: 115)], hierarchy: .process,
            window: window)
        let sent = rows[0].activitySent
        #expect(sent.count == 12)
        #expect(Array(sent[0..<5]) == [20, 20, 20, 20, 20])
        #expect(sent[5] == 0)
        #expect(sent[11] == 7)
        #expect(sent.reduce(0, +) == rows[0].sent)
    }

    @Test("a connection that was open before the window puts only its share of the data into it", .publicSuffixList)
    func dataFromBeforeTheWindowStaysOutOfIt() {
        let window = ActivityWindow(start: treeStart, end: treeStart.addingTimeInterval(120), count: 12)
        let rows = MonitorAggregator.rows(
            [c("1", host: "a.example", sent: 1800, from: -120, to: 60), c("2", host: "a.example", sent: 100, from: -95, to: 5)], hierarchy: .process,
            window: window)
        #expect(rows[0].activitySent == [105, 100, 100, 100, 100, 100, 0, 0, 0, 0, 0, 0])
        #expect(rows[0].sent == 1900, "the row itself still says what the connections sent in all")
    }

    @Test("a traffic row carries the helper except when it is the app")
    func trafficRowsCarryTheHelperExceptWhenItIsTheApp() throws {
        func row(via: String) throws -> TrafficConnectionRow {
            try JSONDecoder().decode(
                TrafficConnectionRow.self,
                from: Data(
                    (#"{"connectionID":"x","process":"\#(codium)","remotePort":22,"outcome":"allowed","firstSeen":0,"lastSeen":0,"#
                        + #""bytesIn":0,"bytesOut":0,"via":"\#(via)"}"#)
                        .utf8))
        }
        #expect(MonitorConnection(traffic: try row(via: ssh)).via == ssh)
        #expect(MonitorConnection(traffic: try row(via: codium)).via == nil)
    }

    @Test("two programs or helpers with one name keep their own rows, so a row's rule names what the row shows", .publicSuffixList)
    func programsWithOneNameKeepTheirOwnRows() {
        let paths = ["/usr/bin/python3", "/opt/homebrew/bin/python3"]
        let two = paths.enumerated().map { i, path in
            MonitorConnection(id: "\(i)", processPath: path, host: "a.example.com", remoteAddress: "192.0.2.1", firstSeen: treeStart)
        }
        let rows = MonitorAggregator.rows(two, hierarchy: .process)
        #expect(Set(rows.compactMap(\.subtitle)) == Set(paths))
        #expect(rows.map(\.connections) == [1, 1])
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(MonitorAggregator.rows(two, hierarchy: .domain).first?.children?.count == 2)
        let helpers = [c("1", host: "a.example.com", via: ssh), c("2", host: "a.example.com", via: "/opt/homebrew/bin/ssh")]
        let under = MonitorAggregator.rows(helpers, hierarchy: .process).first?.children ?? []
        #expect(Set(under.compactMap(\.via)) == [ssh, "/opt/homebrew/bin/ssh"])
    }
}
