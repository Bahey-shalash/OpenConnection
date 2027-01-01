import AgentClient
import Foundation
import PolicyCore
import Synchronization
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `log-traffic --destinations` and `erase-history` (history-store-design.md, section 9, answers 2 and 4).
struct HistoryCommandsTests {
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

    /// Very short connections often get no amount from macOS, and "0 B" claimed that nothing was sent.
    @Test("an amount that nobody reported is a question mark", arguments: [TrafficOutcome.allowed, .denied])
    func anUnreportedAmountIsAQuestionMark(outcome: TrafficOutcome) async {
        let isAllowed = outcome == .allowed
        let row = TrafficConnectionRow(
            connectionID: "x", process: "/bin/app", remoteAddress: "192.0.2.7", remotePort: 443, outcome: outcome, firstSeen: 1_793_199_000,
            lastSeen: 1_793_199_000, bytesIn: 0, bytesOut: 0)
        let shown = isAllowed ? "  in=? out=?  " : "  in=0 B out=0 B  "
        #expect(LogCommands.row(row, zone: .gmt).contains(shown))
        let none = TrafficDestinationRow(
            process: "/bin/app", host: "example.com", firstSeen: 1_793_199_000, lastSeen: 1_793_199_000, connections: 2, allowed: isAllowed ? 1 : 0,
            denied: isAllowed ? 1 : 2, bytesIn: 0, bytesOut: 0, ruleID: nil, remoteAddress: nil)
        #expect(LogCommands.line(none, zone: .gmt).contains(shown))
        #expect(Format.amounts(in: 0, out: 5, wasAllowed: true) == "in=0 B out=5 B")
    }

    // MARK: log-traffic --destinations

    @Test("destinations lists pairs newest first with all time by default")
    func destinationsListsPairsNewestFirstWithAllTimeByDefault() async throws {
        let s = service()
        let r = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        #expect(r.status == 0, "\(r.err)")
        let lines = r.out.split(separator: "\n").map(String.init)
        #expect(lines.count == 3, "\(r.out)")
        #expect(
            lines[0] == "2026-10-28 14:50:00  /usr/bin/curl  -> example.com  connections=3 (3 allowed, 0 denied)  in=2.0 KiB out=100 B  "
                + "first=2026-09-21 14:13:20  rule=r1  [203.0.113.9]")
        #expect(lines[1].contains("/Applications/Safari.app  -> ads.example.net  connections=2 (0 allowed, 2 denied)"), "\(lines[1])")
        #expect(lines[2].contains("rule=-") && !lines[2].contains("["), "no rule and no address: nothing in brackets: \(lines[2])")
        let q = try #require(s.destinationQueries.first)
        #expect(q.windowSeconds == nil, "all time")
        #expect(q.sort == .lastSeenDescending)
        #expect(q.includeOtherUsers == nil)
    }

    @Test("a pair of a system account says whose it is, one of a person does not")
    func aPairOfASystemAccountSaysWhoseItIs() async throws {
        let s = service()
        s.destinations?[0].userID = 0
        s.destinations?[1].userID = 501
        let lines = await invoke(["log-traffic", "--destinations"], service: s, now: now).out.split(separator: "\n")
        #expect(lines[0].hasSuffix("  user=0") && !lines[1].contains("user="), "\(lines)")
    }

    @Test("the filters the window and the limit are sent")
    func theFiltersTheWindowAndTheLimitAreSent() async throws {
        let s = service()
        let r = await invoke(
            [
                "log-traffic", "--destinations", "-b", "2026-10-27 12:00:00", "--process", "/usr/bin/curl", "--host", "example", "--outcome", "allowed",
                "--limit", "1"
            ],
            service: s, now: now)
        #expect(r.status == 0, "\(r.err)")
        let q = try #require(s.destinationQueries.last)
        #expect(q.windowSeconds == Int64(1_793_200_000 - 1_793_102_400), "begin date to now")
        #expect(q.process == nil && q.hostContains == nil, "the CLI matches the texts itself: the service wants a whole path")
        #expect(q.outcome == .allowed)
        #expect(r.out.split(separator: "\n").count == 1)
    }

    @Test("a long list is read in pages of500")
    func aLongListIsReadInPagesOf500() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        s.destinations = (0..<1_200).map { pair("h\($0).example", last: 1_793_000_000 + Int64($0)) }
        let r = await invoke(["log-traffic", "--destinations", "--json", "--limit", "1100"], service: s, now: now)
        #expect(r.status == 0, "\(r.err)")
        #expect(try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(r.out.utf8)).count == 1_100)
        #expect(s.destinationQueries.map(\.offset) == [0, 500, 1_000])
        #expect(s.destinationQueries.map(\.limit) == [500, 500, 100])
    }

    @Test("JSON prints the rows and an empty list says so")
    func jSONPrintsTheRowsAndAnEmptyListSaysSo() async throws {
        let s = service()
        let j = await invoke(["log-traffic", "--destinations", "-j"], service: s, now: now)
        #expect(
            try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(j.out.utf8)).map(\.host) == [
                "example.com", "ads.example.net", "old.example.org"
            ])
        s.destinations = []
        let none = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        #expect(none.status == 0)
        #expect(none.out.contains("No destinations recorded."), "\(none.out)")
        let json = await invoke(["log-traffic", "--destinations", "--json"], service: s, now: now)
        #expect(try WireCoding.decoder.decode([TrafficDestinationRow].self, from: Data(json.out.utf8)).count == 0)
    }

    @Test("options that do not apply and modes that exclude each other are usage errors")
    func optionsThatDoNotApplyAndModesThatExcludeEachOtherAreUsageErrors() async throws {
        let s = service()
        let refused = [
            ["--rule", "r1"], ["--min-bytes", "5"], ["-e", "2026-10-28 00:00:00"], ["-s"], ["--interval", "5"], ["--count", "2"], ["--top", "process"],
            ["--geo"],
            ["--group-by", "country"], ["-b", "2030-01-01"]
        ]
        for extra in refused {
            let r = await invoke(["log-traffic", "--destinations"] + extra, service: s, now: now)
            #expect(r.status == 2, "\(extra): \(r.err)")
        }
        #expect(s.destinationQueries.isEmpty, "nothing reached the service")
    }

    @Test("a service without the call answers not supported")
    func aServiceWithoutTheCallAnswersNotSupported() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let r = await invoke(["log-traffic", "--destinations"], service: s, now: now)
        #expect(r.status == 3)
        #expect(r.err.contains("not supported"), "\(r.err)")
    }

    @Test("the map accepts a window longer than thirty days")
    func theMapAcceptsAWindowLongerThanThirtyDays() async throws {
        let s = service()
        s.geo = Wire.make(
            ["windowSeconds": 3600, "groupBy": "location", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true]
                as [String: Any])
        let r = await invoke(["log-traffic", "--geo", "-b", "2024-01-01 00:00:00"], service: s, now: now)
        #expect(r.status == 0, "\(r.err)")
        let geoQuery = try #require(s.geoQueries.last)
        #expect((geoQuery.windowSeconds ?? 0) > 2_592_000)
        let far = await invoke(["log-traffic", "--geo", "-b", "1020-01-01 00:00:00"], service: s, now: now)
        #expect(far.status == 2, "more than the service's 1,000 years")
        #expect(far.err.contains("1,000 years"), "\(far.err)")
    }

    // MARK: accept-statistics-rollback

    @Test("accepting a rollback needs a confirmation, and then asks the service")
    func acceptingARollbackNeedsAConfirmation() async throws {
        let s = service()
        let refused = await invoke(["accept-statistics-rollback"], service: s)
        #expect(refused.status == 2)
        #expect(refused.err.contains("--yes"), "\(refused.err)")
        #expect(s.rollbackAccepts == 0)
        let accepted = await invoke(["accept-statistics-rollback", "--yes"], service: s)
        #expect(accepted.status == 0)
        #expect(accepted.out.contains("Statistics store: ok"), "\(accepted.out)")
        #expect(s.rollbackAccepts == 1)
    }

    // MARK: erase-history

    private func erased(connections: Int = 1_415, destinations: Int = 320, ruleUsage: Int = 0) -> EraseHistoryResult {
        EraseHistoryResult(connections: connections, destinations: destinations, ruleUsage: ruleUsage, generation: 42)
    }

    @Test("without a confirmation nothing is erased")
    func withoutAConfirmationNothingIsErased() async throws {
        let s = service()
        s.eraseResult = erased()
        let r = await invoke(["erase-history"], service: s)
        #expect(r.status == 2)
        #expect(r.err.contains("--yes") && r.err.contains("cannot be undone"), "\(r.err)")
        #expect(s.eraseRequests.isEmpty)
        #expect(s.calls.isEmpty)
    }

    @Test("a dry run says what would happen and changes nothing")
    func aDryRunSaysWhatWouldHappenAndChangesNothing() async throws {
        let s = service()
        s.eraseResult = erased()
        let kept = await invoke(["erase-history", "--dry-run"], service: s)
        #expect(kept.status == 0, "\(kept.err)")
        #expect(kept.out.contains("Would erase") && kept.out.contains("rule usage stays") && kept.out.contains("Nothing was changed."), "\(kept.out)")
        let everything = await invoke(["erase-history", "-n", "--include-rule-usage"], service: s)
        #expect(everything.out.contains("the rule usage too"), "\(everything.out)")
        #expect(s.eraseRequests.isEmpty)
    }

    @Test("confirmed erase calls the service and reports what went away")
    func confirmedEraseCallsTheServiceAndReportsWhatWentAway() async throws {
        let s = service()
        s.eraseResult = erased()
        let r = await invoke(["erase-history", "--yes"], service: s)
        #expect(r.status == 0, "\(r.err)")
        #expect(s.eraseRequests == [false])
        #expect(r.out.contains("Erased 1415 connections and 320 destinations"), "\(r.out)")
        #expect(r.out.contains("rule usage kept") && r.out.contains("generation 42"), "\(r.out)")
        s.eraseResult = erased(ruleUsage: 12)
        let all = await invoke(["erase-history", "-y", "--include-rule-usage"], service: s)
        #expect(s.eraseRequests == [false, true])
        #expect(all.out.contains("rule usage of 12 rules erased"), "\(all.out)")
        let json = await invoke(["erase-history", "--yes", "--json"], service: s)
        #expect(try WireCoding.decoder.decode(EraseHistoryResult.self, from: Data(json.out.utf8)).generation == 42)
    }

    @Test("a service without the call answers not supported and nothing else is accepted")
    func aServiceWithoutTheCallAnswersNotSupportedAndNothingElseIsAccepted() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let none = await invoke(["erase-history", "--yes"], service: s)
        #expect(none.status == 3)
        s.eraseResult = erased()
        let stray = await invoke(["erase-history", "--yes", "everything"], service: s)
        #expect(stray.status == 2, "a stray word is not a confirmation")
        let help = await invoke(["erase-history", "--help"], service: s)
        #expect(help.status == 0)
        #expect(help.out.contains("--yes") && help.out.contains("--include-rule-usage") && help.out.contains("administrator"), "\(help.out)")
    }

    // MARK: the file an older version left

    @Test("erase-history also removes the destinations file an older version left, and says so")
    func eraseHistoryAlsoRemovesTheDestinationsFileAnOlderVersionLeft() async throws {
        let s = service()
        s.eraseResult = erased()
        let calls = Mutex(0)
        let out = BufferSink()
        let err = BufferSink()
        var env = makeEnvironment(s, files: MemoryFiles(), now: now, out: out, err: err)
        env.removeLeftoverDestinations = {
            calls.withLock { $0 += 1 }
            return ["destinations.csv", "destinations.state.json"]
        }
        let status = await CLI.run(["erase-history", "--yes"], env: env)
        #expect(status == 0, "\(err.text)")
        #expect(calls.withLock { $0 } == 1)
        #expect(out.text.contains("Removed an older destinations file: destinations.csv, destinations.state.json."), "\(out.text)")
    }

    @Test("a refused erase still removes the leftover file, and the refusal is reported")
    func aRefusedEraseStillRemovesTheLeftoverFile() async throws {
        let s = FakeService(configuration: sampleConfiguration())
        let calls = Mutex(0)
        let err = BufferSink()
        var env = makeEnvironment(s, files: MemoryFiles(), now: now, err: err)
        env.removeLeftoverDestinations = {
            calls.withLock { $0 += 1 }
            return []
        }
        let status = await CLI.run(["erase-history", "--yes"], env: env)
        #expect(status == 3, "the service has no erase call")
        #expect(calls.withLock { $0 } == 1)
        #expect(err.text.contains("not supported"), "\(err.text)")
    }

    @Test("a dry run removes nothing")
    func aDryRunRemovesNothing() async throws {
        let s = service()
        let calls = Mutex(0)
        var env = makeEnvironment(s, files: MemoryFiles(), now: now)
        env.removeLeftoverDestinations = {
            calls.withLock { $0 += 1 }
            return []
        }
        _ = await CLI.run(["erase-history", "--dry-run"], env: env)
        #expect(calls.withLock { $0 } == 0)
    }

    @Test("only the two leftover files are removed from their folder; other files and links stay")
    func theLeftoverFilesAreRemovedFromTheirFolderAndNothingElse() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-leftovers-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("process,process_path\n".utf8).write(to: folder.appendingPathComponent("destinations.csv"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("destinations.state.json"))
        try Data("keep".utf8).write(to: folder.appendingPathComponent("rules.json"))
        // A link that leads nowhere is removed itself, and nothing it points to is made.
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("destinations.csv.bak"), withDestinationURL: folder.appendingPathComponent("missing"))
        #expect(try LeftoverDestinations.remove(in: folder) == ["destinations.csv", "destinations.state.json"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["destinations.csv.bak", "rules.json"])
        #expect(try LeftoverDestinations.remove(in: folder) == [], "a second run finds nothing")
    }
}
