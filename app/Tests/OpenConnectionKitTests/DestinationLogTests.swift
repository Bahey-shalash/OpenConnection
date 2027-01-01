import Clocks
import Foundation
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// The places the History page shows. The service keeps the list; this log reads it, holds it in memory, and writes a CSV only when asked.
@MainActor struct DestinationLogTests {
    private let scratch = ScratchFolder("destination-log")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(
        _ host: String, process: String = "/usr/bin/curl", first: Int64 = 1_799_996_400, last: Int64 = 1_799_999_000, connections: UInt64 = 3,
        allowed: UInt64 = 3, denied: UInt64 = 0, bytesIn: UInt64 = 2_048, bytesOut: UInt64 = 100, rule: String? = nil, address: String? = "203.0.113.9",
        location: TrafficLocation? = nil
    ) -> TrafficDestinationRow {
        TrafficDestinationRow(
            process: process, host: host, firstSeen: first, lastSeen: last, connections: connections, allowed: allowed, denied: denied,
            bytesIn: bytesIn, bytesOut: bytesOut, ruleID: rule, remoteAddress: address, location: location)
    }

    private func service(_ rows: [TrafficDestinationRow]) -> FakeTraffic {
        let traffic = FakeTraffic()
        traffic.destinationRows = rows
        return traffic
    }

    @Test("a read turns the service's rows into places, with their counters, place and rule")
    func aReadTurnsTheServiceRowsIntoPlaces() async throws {
        let located = TrafficLocation(kind: .located, countryCode: "DE", city: "Berlin", latitude: 52.5, longitude: 13.4)
        let traffic = service([
            row("example.com", rule: "r1", location: located),
            row("ads.example.net", process: "/Applications/Safari.app", connections: 2, allowed: 0, denied: 2)
        ])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        #expect(log.records.count == 2)
        let first = try #require(log.records.first { $0.destination == "example.com" })
        #expect(first.processPath == "/usr/bin/curl" && first.processName == "curl")
        #expect(first.addresses == ["203.0.113.9"] && first.ports.isEmpty, "the service keeps no ports")
        #expect(first.connections == 3 && first.denied == 0 && first.lastOutcome == .allowed)
        #expect(first.bytesSent == 100 && first.bytesReceived == 2_048)
        #expect(first.lastRuleID == "r1" && first.country == "DE" && first.city == "Berlin")
        #expect(first.lastSeen == Date(timeIntervalSince1970: 1_799_999_000) && first.firstSeen == Date(timeIntervalSince1970: 1_799_996_400))
        let second = try #require(log.records.first { $0.destination == "ads.example.net" })
        #expect(second.lastOutcome == .denied && second.denied == 2)
        #expect(log.lastError == nil && log.lastRefreshed == now)
        #expect(traffic.destinationQueries.first?.sort == .lastSeenDescending)
    }

    @Test("a read asked for while another runs brings what is new since that one")
    func aSecondReadBringsWhatIsNew() async throws {
        let traffic = service([])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        let (held, open) = AsyncStream.makeStream(of: Void.self)
        traffic.beforeDestinationsAnswer = { for await _ in held {} }
        let first = Task { await log.refresh() }
        await until("the first read has its rows") { traffic.destinationQueries.count == 1 }
        traffic.destinationRows = [row("example.com")]
        let second = Task { await log.refresh() }
        await Task.yield()
        await log.refreshIfDue()  // the regular one does not line up behind it
        open.finish()
        await first.value
        await second.value
        #expect(log.records.map(\.destination) == ["example.com"])
        #expect(traffic.destinationQueries.count == 2)
    }

    @Test("history recorded while the app was closed is there when it opens")
    func historyRecordedWhileClosedIsThereWhenItOpens() async throws {
        // The service recorded these last week, with no app running. The app starts now and has seen none of the connections.
        let lastWeek = Int64(now.timeIntervalSince1970) - 7 * 86_400
        let traffic = service([row("old.example.org", first: lastWeek, last: lastWeek + 60)])
        let log = DestinationLog(clock: ManualClock(now: now))
        #expect(log.records.isEmpty, "nothing is known before the first read")
        log.source = { traffic }
        await log.refresh()
        let place = try #require(log.records.first)
        #expect(place.destination == "old.example.org")
        #expect(place.lastSeen == Date(timeIntervalSince1970: TimeInterval(lastWeek + 60)))
    }

    @Test("a pair that was both allowed and denied has no single last verdict")
    func aMixedPairHasNoSingleLastVerdict() async throws {
        let traffic = service([row("mixed.example.com", connections: 2, allowed: 1, denied: 1)])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        #expect(log.records.first?.lastOutcome == .unknown)
    }

    @Test("a long list is read in pages of at most a thousand, and the read ends when the list does")
    func aLongListIsReadInPages() async throws {
        let traffic = service((0..<2_500).map { row("h\($0).example", last: 1_799_000_000 + Int64($0)) })
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        #expect(log.records.count == 2_500)
        #expect(traffic.destinationQueries.map(\.offset) == [0, 1_000, 2_000])
        #expect(traffic.destinationQueries.map(\.limit) == [1_000, 1_000, 1_000])
        // Newest first: the first row on the list is the one seen last.
        #expect(log.records.first?.destination == "h2499.example")
    }

    @Test("a failed read keeps the places it had and says why")
    func aFailedReadKeepsThePlacesAndSaysWhy() async throws {
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        traffic.failure = CocoaError(.fileReadUnknown)
        await log.refresh()
        #expect(log.records.map(\.destination) == ["example.com"])
        #expect(log.lastError?.contains("could not be read from the service") == true, "\(log.lastError ?? "nil")")
    }

    @Test("without a service there is nothing to read and nothing changes")
    func withoutAServiceNothingChanges() async throws {
        let log = DestinationLog(clock: ManualClock(now: now))
        await log.refresh()
        #expect(log.records.isEmpty && log.lastRefreshed == nil && log.lastError == nil)
    }

    @Test("a read again within a minute is skipped, and a later look reads again")
    func aReadWithinAMinuteIsSkipped() async throws {
        let clock = ManualClock(now: now)
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: clock)
        log.source = { traffic }
        await log.refreshIfDue()
        await log.refreshIfDue()
        #expect(traffic.destinationQueries.count == 1)
        clock.advance(by: DestinationLog.refreshInterval)
        await log.refreshIfDue()
        #expect(traffic.destinationQueries.count == 2)
    }

    /// Right after a site was blocked, History still showed the time from before, for up to a minute.
    @Test("a page on screen reads only what is new, and everything again after a minute")
    func aPageOnScreenReadsWhatIsNew() async throws {
        let clock = ManualClock(now: now)
        let traffic = service([row("old.example", last: 1_799_990_000), row("ads.example", last: 1_799_999_000)])
        let log = DestinationLog(clock: clock)
        log.source = { traffic }
        await log.refreshNewest()
        #expect(traffic.destinationQueries.map(\.limit) == [1_000], "the first look reads everything")
        traffic.destinationRows = [
            row("old.example", last: 1_799_990_000), row("ads.example", last: 1_800_000_000, connections: 4, denied: 1),
            row("new.example", last: 1_800_000_001)
        ]
        await log.refreshNewest()
        #expect(traffic.destinationQueries.map(\.limit) == [1_000, DestinationLog.newestCount])
        #expect(log.records.map(\.destination) == ["new.example", "ads.example", "old.example"])
        #expect(log.records.first { $0.destination == "ads.example" }?.connections == 4, "its new counts, once")
        clock.advance(by: DestinationLog.refreshInterval)
        await log.refreshNewest()
        #expect(traffic.destinationQueries.map(\.limit) == [1_000, DestinationLog.newestCount, 1_000])
    }

    @Test("forgetting forgets the rows in memory only; the service's list stays")
    func forgettingLeavesTheServiceList() async throws {
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        log.forget()
        #expect(log.records.isEmpty && log.lastRefreshed == nil)
        #expect(traffic.destinationRows.count == 1)
    }

    @Test("a read that was under way when the history was erased brings no row back")
    func aReadUnderWayBringsNothingBackAfterForget() async throws {
        let traffic = service([row("secret.example.com")])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        let (held, open) = AsyncStream.makeStream(of: Void.self)
        traffic.beforeDestinationsAnswer = { for await _ in held {} }
        let read = Task { await log.refresh() }
        await until("the read has its rows") { traffic.destinationQueries.count == 1 }
        log.forget()
        open.finish()
        await read.value
        #expect(log.records.isEmpty)
        #expect(log.lastRefreshed == nil, "the next look reads again")
    }

    @Test("a clock set back does not stop the reads until the old time is reached again")
    func aClockSetBackDoesNotStopTheReads() async throws {
        let clock = ManualClock(now: now)
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: clock)
        log.source = { traffic }
        await log.refreshIfDue()
        clock.advance(by: -3600)
        await log.refreshIfDue()
        #expect(traffic.destinationQueries.count == 2)
        clock.advance(by: -3600)
        await log.refreshNewest()
        #expect(traffic.destinationQueries.map(\.limit) == [1_000, 1_000, 1_000], "everything again: nobody knows how long it has been")
    }

    @Test("a clock set back does not stop the Monitor's poll")
    func aClockSetBackDoesNotStopThePoll() {
        let clock = ManualClock(now: now)
        let feed = MonitorFeed(clock: clock)
        #expect(feed.scheduledRefreshIsDue())
        clock.advance(by: -3600)
        #expect(feed.scheduledRefreshIsDue())
        #expect(!feed.scheduledRefreshIsDue(), "and not again right away")
    }

    @Test("reading and showing write no file: no places file is created by default")
    func readingWritesNoFile() async throws {
        let files = InMemoryFileSystem()
        let leftover = URL(fileURLWithPath: "/oc-test/OpenConnection/destinations.csv")
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: ManualClock(now: now), leftoverFile: leftover, fileSystem: files)
        log.source = { traffic }
        await log.refresh()
        log.show([DestinationsScreenFakes.record("other.example.com")])
        #expect(files.replacements.isEmpty, "nothing is written")
        #expect(files.paths.filter { $0 != "/" }.isEmpty, "not even a folder is made")
    }

    @Test("an export writes exactly the copy asked for and leaves the rows alone")
    func anExportWritesOnlyTheCopy() throws {
        let folder = try scratch.directory()
        let log = DestinationLog(clock: ManualClock(now: now))
        log.show([DestinationsScreenFakes.record("a.example.com"), DestinationsScreenFakes.record("b.example.com")])
        let copy = folder.appendingPathComponent("copy.csv")
        try log.export([DestinationsScreenFakes.record("b.example.com")], to: copy)
        #expect(try String(contentsOf: copy, encoding: .utf8).contains("b.example.com"))
        #expect(!(try String(contentsOf: copy, encoding: .utf8)).contains("a.example.com"))
        #expect(log.records.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["copy.csv"], "no other file is made")
    }

    @Test("the CSV copy has the documented columns and quotes what spreadsheets would misread")
    func theCSVCopyQuotesWhatSpreadsheetsWouldMisread() {
        var odd = DestinationRecord(
            key: "x", processPath: "/usr/local/bin/=cmd, \"odd\"", destination: "x.example.net",
            firstSeen: Date(timeIntervalSince1970: 1_800_000_005), lastSeen: Date(timeIntervalSince1970: 1_800_000_006))
        odd.addresses = ["198.51.100.1"]
        odd.ports = [80]
        odd.connections = 1
        odd.bytesSent = 1
        odd.bytesReceived = 2
        odd.lastOutcome = .allowed
        let text = DestinationLog.csv([odd])
        let expected = [
            "process,process_path,destination,addresses,ports,first_seen,last_seen,connections,denied,bytes_sent,bytes_received,"
                + "last_verdict,country,city,rule_id",
            "\"'=cmd, \"\"odd\"\"\",\"/usr/local/bin/=cmd, \"\"odd\"\"\","
                + "x.example.net,198.51.100.1,80,2027-01-15T08:00:05Z,2027-01-15T08:00:06Z,1,0,1,2,allowed,,,",
            ""
        ].joined(separator: "\n")
        #expect(text == expected, "\(text)")
    }

    @Test("a line ending of two characters in a file name does not start a new row of the CSV copy")
    func aLineEndingOfTwoCharactersDoesNotStartANewRow() {
        #expect(DestinationLog.quote("/tmp/a\r\nb") == "\"/tmp/a\r\nb\"")
        // A combining mark on a quotation mark or a comma makes another character of it, which still splits the row.
        #expect(DestinationLog.quote("a,\u{301}b") == "\"a,\u{301}b\"")
        #expect(DestinationLog.quote("a\"\u{301}b") == "\"a\"\"\u{301}b\"")
        #expect(DestinationLog.quote("plain name") == "plain name")
    }

    @Test("removing the leftovers removes the CSV and its state file, and nothing else")
    func removingTheLeftoversRemovesOnlyThose() throws {
        let files = InMemoryFileSystem()
        let folder = URL(fileURLWithPath: "/oc-test/OpenConnection", isDirectory: true)
        try files.createDirectory(folder, mode: 0o700)
        let csv = folder.appendingPathComponent("destinations.csv")
        let state = folder.appendingPathComponent("destinations.state.json")
        let keep = folder.appendingPathComponent("other.txt")
        files.seed(csv, Data("process\n".utf8))
        files.seed(state, Data("{}".utf8))
        files.seed(keep, Data("keep".utf8))
        let log = DestinationLog(clock: ManualClock(now: now), leftoverFile: csv, fileSystem: files)
        log.removeLeftovers()
        #expect(!files.exists(csv) && !files.exists(state))
        #expect(files.exists(keep))
        #expect(log.lastError == nil)
        log.removeLeftovers()
        #expect(log.lastError == nil, "a second run finds nothing and is not an error")
    }
}

extension DestinationLogTests {
    @Test("rows let go while a read is under way do not come back with it, and the next to need them reads again")
    func aReadThatWasOvertakenBringsNothing() async throws {
        let traffic = service([row("example.com")])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        #expect(log.isOnItsWay, "nothing was read yet")
        let (held, open) = AsyncStream.makeStream(of: Void.self)
        traffic.beforeDestinationsAnswer = { for await _ in held {} }
        let read = Task { await log.refresh() }
        await until("the read has its rows") { traffic.destinationQueries.count == 1 }
        log.release()
        open.finish()
        await read.value
        #expect(log.records.isEmpty && log.lastRefreshed == nil && log.isOnItsWay)
        traffic.beforeDestinationsAnswer = nil
        await log.load()
        #expect(log.records.map(\.destination) == ["example.com"] && !log.isOnItsWay)
        await log.load()
        #expect(traffic.destinationQueries.count == 2, "what is here is not read again")
    }

    @Test("a read that failed leaves nothing on its way, so the page says what is wrong")
    func aFailedReadIsNotOnItsWay() async throws {
        let traffic = service([])
        traffic.failure = CocoaError(.fileReadUnknown)
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.load()
        #expect(!log.isOnItsWay && log.lastError != nil)
    }
}

extension DestinationLogTests {
    @Test("the log knows when the service keeps more places than it reads")
    func theLogKnowsThatItIsCut() async {
        let traffic = service((0..<DestinationLog.maximumRecords).map { row("h\($0).example", last: 1_799_000_000 + Int64($0)) })
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        traffic.destinationRows.removeLast()
        await log.refresh()
        #expect(!log.isCut && log.records.count == DestinationLog.maximumRecords - 1)
        traffic.destinationRows += [row("older.example", last: 1), row("oldest.example", last: 0)]
        await log.refresh()
        #expect(log.isCut && log.records.count == DestinationLog.maximumRecords)
        log.release()
        #expect(!log.isCut)
    }

    /// An administrator sees what the service accounts did too, and the same tool runs as root and as the person.
    @Test("a site that one program reached for two accounts is one line with the numbers of both")
    func aSiteOfTwoAccountsAddsUp() async throws {
        func mine(last: Int64 = 1_799_999_000, connections: UInt64 = 3) -> TrafficDestinationRow {
            var row = row("example.com", first: 1_799_996_400, last: last, connections: connections, allowed: connections, bytesIn: 2_000, bytesOut: 100)
            row.userID = 501
            return row
        }
        var root = row(
            "example.com", first: 1_799_000_000, last: 1_799_998_000, connections: 5, allowed: 4, denied: 1, bytesIn: 40, bytesOut: 7, address: "203.0.113.10")
        root.userID = 0
        let traffic = service([mine(), root, row("other.example", last: 1_799_998_500)])
        let log = DestinationLog(clock: ManualClock(now: now))
        log.source = { traffic }
        await log.refresh()
        #expect(log.records.map(\.destination) == ["example.com", "other.example"])
        let both = try #require(log.records.first)
        #expect(both.connections == 8 && both.denied == 1 && both.bytesReceived == 2_040 && both.bytesSent == 107)
        #expect(both.firstSeen.timeIntervalSince1970 == 1_799_000_000 && both.lastSeen.timeIntervalSince1970 == 1_799_999_000)
        #expect(both.lastOutcome == .unknown, "allowed for one, and blocked once for the other")
        #expect(both.addresses == ["203.0.113.9", "203.0.113.10"])
        // Reading again brings the same numbers, and a new connection of one account leaves the other's in.
        await log.refreshNewest()
        #expect(log.records.first == both)
        traffic.destinationRows = [mine(last: 1_800_000_000, connections: 4), root]
        await log.refreshNewest()
        #expect(log.records.first?.connections == 9 && log.records.first?.bytesReceived == 2_040)
        root.connections = 6
        root.allowed = 5
        root.lastSeen = 1_800_000_005
        traffic.destinationRows = [root]
        await log.refreshNewest()
        #expect(log.records.map(\.connections) == [10, 3])
    }
}
