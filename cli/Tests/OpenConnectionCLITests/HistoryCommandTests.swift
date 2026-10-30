import XCTest
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionCLI
import PolicyWire

/// `log-traffic --destinations` and `erase-history` (history-store-design.md, section 9, answers 2 and 4).
final class HistoryCommandTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_200_000)

    private func pair(
        _ host: String, process: String = "/usr/bin/curl", first: Int64 = 1_790_000_000, last: Int64, connections: UInt64 = 3, allowed: UInt64 = 3,
        denied: UInt64 = 0,
        rule: String? = nil, address: String? = "203.0.113.9"
    ) -> TrafficDestinationRow {
        TrafficDestinationRow(
            process: process, host: host, firstSeen: first, lastSeen: last, connections: connections, allowed: allowed, denied: denied, bytesIn: 2_048,
            bytesOut: 100, ruleID: rule, remoteAddress: address)
    }

    private func service() -> FakeService {
        let s = FakeService(configuration: sampleConfiguration())
        s.destinations = [
            pair("example.com", last: 1_793_199_000, rule: "r1"),
            pair("ads.example.net", process: "/Applications/Safari.app", last: 1_793_100_000, connections: 2, allowed: 0, denied: 2),
            pair("old.example.org", last: 1_700_000_000, address: nil)
        ]
        return s
    }

    // MARK: log-traffic --destinations

    func testDestinationsListsPairsNewestFirstWithAllTimeByDefault() async throws {
        let s = service()
        let r = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        XCTAssertEqual(r.status, 0, r.err)
        let lines = r.out.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3, r.out)
        XCTAssertEqual(
            lines[0],
            "2026-10-28 14:50:00  /usr/bin/curl  -> example.com  connections=3 (3 allowed, 0 denied)  in=2.0 KiB out=100 B  "
                + "first=2026-09-21 14:13:20  rule=r1  [203.0.113.9]"
        )
        XCTAssertTrue(lines[1].contains("/Applications/Safari.app  -> ads.example.net  connections=2 (0 allowed, 2 denied)"), lines[1])
        XCTAssertTrue(lines[2].contains("rule=-") && !lines[2].contains("["), "no rule and no address: nothing in brackets: \(lines[2])")
        let q = try XCTUnwrap(s.destinationQueries.first)
        XCTAssertNil(q.windowSeconds, "all time")
        XCTAssertEqual(q.sort, .lastSeenDescending)
        XCTAssertNil(q.includeOtherUsers)
    }

    func testTheFiltersTheWindowAndTheLimitAreSent() async throws {
        let s = service()
        let r = await invoke(
            [
                "log-traffic", "--destinations", "-b", "2026-10-27 12:00:00", "--process", "/usr/bin/curl", "--host", "example", "--outcome", "allowed",
                "--limit", "1"
            ],
            service: s, now: now)
        XCTAssertEqual(r.status, 0, r.err)
        let q = try XCTUnwrap(s.destinationQueries.last)
        XCTAssertEqual(q.windowSeconds, 1_793_200_000 - 1_793_102_400, "begin date to now")
        XCTAssertEqual(q.process, "/usr/bin/curl")
        XCTAssertEqual(q.hostContains, "example")
        XCTAssertEqual(q.outcome, .allowed)
        XCTAssertEqual(q.limit, 1)
        XCTAssertEqual(r.out.split(separator: "\n").count, 1)
    }

    func testALongListIsReadInPagesOf500() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        s.destinations = (0..<1_200).map { pair("h\($0).example", last: 1_793_000_000 + Int64($0)) }
        let r = await invoke(["log-traffic", "--destinations", "--json", "--limit", "1100"], service: s, now: now)
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(r.out.utf8)).count, 1_100)
        XCTAssertEqual(s.destinationQueries.map(\.offset), [0, 500, 1_000])
        XCTAssertEqual(s.destinationQueries.map(\.limit), [500, 500, 100])
    }

    func testJSONPrintsTheRowsAndAnEmptyListSaysSo() async throws {
        let s = service()
        let j = await invoke(["log-traffic", "--destinations", "-j"], service: s, now: now)
        XCTAssertEqual(
            try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(j.out.utf8)).map(\.host),
            ["example.com", "ads.example.net", "old.example.org"])
        s.destinations = []
        let none = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        XCTAssertEqual(none.status, 0)
        XCTAssertTrue(none.out.contains("No destinations recorded."), none.out)
        let json = await invoke(["log-traffic", "--destinations", "--json"], service: s, now: now)
        XCTAssertEqual(try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(json.out.utf8)).count, 0)
    }

    func testOptionsThatDoNotApplyAndModesThatExcludeEachOtherAreUsageErrors() async throws {
        let s = service()
        let refused = [
            ["--rule", "r1"], ["--min-bytes", "5"], ["-e", "2026-10-28 00:00:00"], ["-s"], ["--interval", "5"], ["--count", "2"], ["--top", "process"],
            ["--geo"],
            ["--group-by", "country"], ["-b", "2030-01-01"]
        ]
        for extra in refused {
            let r = await invoke(["log-traffic", "--destinations"] + extra, service: s, now: now)
            XCTAssertEqual(r.status, 2, "\(extra): \(r.err)")
        }
        XCTAssertTrue(s.destinationQueries.isEmpty, "nothing reached the service")
    }

    func testAServiceWithoutTheCallAnswersNotSupported() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let r = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        XCTAssertEqual(r.status, 3)
        XCTAssertTrue(r.err.contains("not supported"), r.err)
    }

    func testTheMapAcceptsAWindowLongerThanThirtyDays() async throws {
        let s = service()
        s.geo = Wire.make(
            ["windowSeconds": 3600, "groupBy": "location", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true]
                as [String: Any])
        let r = await invoke(["log-traffic", "--geo", "-b", "2024-01-01 00:00:00"], service: s, now: now)
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertGreaterThan(try XCTUnwrap(s.geoQueries.last).windowSeconds ?? 0, 2_592_000)
        let far = await invoke(["log-traffic", "--geo", "-b", "1020-01-01 00:00:00"], service: s, now: now)
        XCTAssertEqual(far.status, 2, "more than the service's 1,000 years")
        XCTAssertTrue(far.err.contains("1,000 years"), far.err)
    }

    // MARK: erase-history

    private func erased(connections: Int = 1_415, destinations: Int = 320, ruleUsage: Int = 0) -> EraseHistoryResult {
        EraseHistoryResult(connections: connections, destinations: destinations, ruleUsage: ruleUsage, generation: 42)
    }

    func testWithoutAConfirmationNothingIsErased() async throws {
        let s = service()
        s.eraseResult = erased()
        let r = await invoke(["erase-history"], service: s)
        XCTAssertEqual(r.status, 2)
        XCTAssertTrue(r.err.contains("--yes") && r.err.contains("cannot be undone"), r.err)
        XCTAssertTrue(s.eraseRequests.isEmpty)
        XCTAssertTrue(s.calls.isEmpty)
    }

    func testADryRunSaysWhatWouldHappenAndChangesNothing() async throws {
        let s = service()
        s.eraseResult = erased()
        let kept = await invoke(["erase-history", "--dry-run"], service: s)
        XCTAssertEqual(kept.status, 0, kept.err)
        XCTAssertTrue(kept.out.contains("Would erase") && kept.out.contains("rule usage stays") && kept.out.contains("Nothing was changed."), kept.out)
        let everything = await invoke(["erase-history", "-n", "--include-rule-usage"], service: s)
        XCTAssertTrue(everything.out.contains("the rule usage too"), everything.out)
        XCTAssertTrue(s.eraseRequests.isEmpty)
    }

    func testConfirmedEraseCallsTheServiceAndReportsWhatWentAway() async throws {
        let s = service()
        s.eraseResult = erased()
        let r = await invoke(["erase-history", "--yes"], service: s)
        XCTAssertEqual(r.status, 0, r.err)
        XCTAssertEqual(s.eraseRequests, [false])
        XCTAssertTrue(r.out.contains("Erased 1415 connections and 320 destinations"), r.out)
        XCTAssertTrue(r.out.contains("rule usage kept") && r.out.contains("generation 42"), r.out)
        s.eraseResult = erased(ruleUsage: 12)
        let all = await invoke(["erase-history", "-y", "--include-rule-usage"], service: s)
        XCTAssertEqual(s.eraseRequests, [false, true])
        XCTAssertTrue(all.out.contains("rule usage of 12 rules erased"), all.out)
        let json = await invoke(["erase-history", "--yes", "--json"], service: s)
        XCTAssertEqual(try WireCoding.decoder.decode(EraseHistoryResult.self, from: Data(json.out.utf8)).generation, 42)
    }

    func testAServiceWithoutTheCallAnswersNotSupportedAndNothingElseIsAccepted() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let none = await invoke(["erase-history", "--yes"], service: s)
        XCTAssertEqual(none.status, 3)
        s.eraseResult = erased()
        let stray = await invoke(["erase-history", "--yes", "everything"], service: s)
        XCTAssertEqual(stray.status, 2, "a stray word is not a confirmation")
        let help = await invoke(["erase-history", "--help"], service: s)
        XCTAssertEqual(help.status, 0)
        XCTAssertTrue(help.out.contains("--yes") && help.out.contains("--include-rule-usage") && help.out.contains("administrator"), help.out)
    }
}
