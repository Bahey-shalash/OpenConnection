import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `log` and `log-traffic`: the filters, the streams, the totals, the ranking and the map summary.
struct LogCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    @Test("log filters window and formats")
    func logFiltersWindowAndFormats() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let s = service()
        s.records = [
            Wire.record(
                "f1", path: "/usr/bin/curl", host: "example.com", verdict: .allowed, rule: "r3", at: now.addingTimeInterval(-60), sent: 100, received: 2048),
            Wire.record(
                "f2", path: "/Applications/Safari.app/x", host: nil, address: "198.51.100.9", verdict: .denied, rule: "r1", at: now.addingTimeInterval(-120)),
            Wire.record("f3", path: "/usr/bin/curl", host: "old.example.com", verdict: .allowed, rule: nil, at: now.addingTimeInterval(-7200))
        ]
        let v53 = await invoke(["log"], service: s, now: now)
        let r = v53
        #expect(r.status == 0, "\(r.err)")
        let lines = r.out.split(separator: "\n")
        #expect(lines.count == 2, "the 2 h old entry is outside the default 10 minutes")
        #expect(lines[0].contains("denied") && lines[0].contains("198.51.100.9:443") && lines[0].contains("rule=r1"), "\(lines[0])")
        #expect(lines[1].contains("allowed") && lines[1].contains("example.com:443") && lines[1].contains("recv=2.0 KiB"), "\(lines[1])")
        let v54 = await invoke(["log", "-l", "3h"], service: s, now: now).out.split(separator: "\n")
        #expect(v54.count == 3)
        let v55 = await invoke(["log", "-l", "3h", "--process", "safari"], service: s, now: now).out.split(separator: "\n")
        #expect(v55.count == 1)
        let v56 = await invoke(["log", "-l", "3h", "--outcome", "denied"], service: s, now: now).out.split(separator: "\n")
        #expect(v56.count == 1)
        let v57 = await invoke(["log", "-l", "3h", "--host", "old."], service: s, now: now).out.split(separator: "\n")
        #expect(v57.count == 1)
        let v58 = await invoke(["log", "-l", "3h", "--rule", "r3"], service: s, now: now).out.split(separator: "\n")
        #expect(v58.count == 1)
        let v59 = await invoke(["log", "--outcome", "maybe"], service: s, now: now).status
        #expect(v59 == 2)
        let v60 = await invoke(["log", "-l", "soon"], service: s, now: now).status
        #expect(v60 == 2)
        let j = await invoke(["log", "-j", "-l", "3h"], service: s, now: now)
        let decoder = WireCoding.decoder
        let entries = try decoder.decode([LogCommands.LogEntry].self, from: Data(j.out.utf8))
        #expect(entries.map(\.flowID) == ["f3", "f2", "f1"])
        #expect(entries.last?.bytesReceived == 2048)
        #expect(entries[1].outcome == "denied")
    }

    @Test("log stream prints only new entries")
    func logStreamPrintsOnlyNewEntries() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let s = service()
        let sleeps = SleepLog()
        s.records = [Wire.record("f1", path: "/a", host: "a.example", verdict: .allowed, rule: nil, at: now.addingTimeInterval(-5))]
        let out = BufferSink()
        let err = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, err: err, sleeps: sleeps)
        // After the first poll the fake gains a record, as a live service would.
        sleeps.onSleep = { n in
            if n == 1 { s.records.append(Wire.record("f2", path: "/b", host: "b.example", verdict: .denied, rule: "r1", at: now.addingTimeInterval(-1))) }
        }
        let status = await CLI.run(["log", "-s", "--count", "3", "--interval", "0.5"], env: env)
        #expect(status == 0, "\(err.text)")
        #expect(out.text.split(separator: "\n").count == 2, "\(out.text)")
        #expect(sleeps.intervals == [0.5, 0.5])
    }

    @Test("a connection that came in points the other way and names the port of this Mac")
    func aConnectionThatCameInPointsTheOtherWay() async throws {
        let s = service()
        var row = Wire.row("in", process: "/usr/sbin/sshd", host: nil, first: 1_793_100_000, last: 1_793_100_050)
        row.remotePort = 22
        row.direction = .incoming
        s.rows = [row, Wire.row("out", first: 1_793_100_000, last: 1_793_100_050)]
        let out = await invoke(["log-traffic", "-b", "2026-10-27"], service: s).out
        #expect(out.contains("/usr/sbin/sshd  <- 93.184.216.34 on port 22  "), "\(out)")
        #expect(out.contains("/usr/bin/curl  -> example.com:443  "), "\(out)")
    }

    @Test("log traffic totals range filters and paging")
    func logTrafficTotalsRangeFiltersAndPaging() async throws {
        let s = service()
        let v61 = await invoke(["log-traffic"], service: s)
        let totals = v61
        #expect(totals.out.contains("Totals: in 1.5 KiB, out 500 B, 4 connections (3 allowed, 1 denied), 2 active"), "\(totals.out)")
        s.rows = (0..<7).map { (i: Int) -> TrafficConnectionRow in
            let first: Int64 = 1_793_100_000 + Int64(i) * 100
            let closed: Int64? = i == 6 ? nil : 1_793_100_060
            return Wire.row(
                "c\(i)", outcome: i % 2 == 0 ? "allowed" : "denied", first: first, last: first + 50, closed: closed, bytesIn: UInt64(i) * 1000, bytesOut: 10,
                rule: i == 3 ? "r1" : nil)
        }
        let r = await invoke(["log-traffic", "-b", "2026-10-27 10:00:00"], service: s)
        #expect(r.status == 0, "\(r.err)")
        let q = try #require(s.lastQuery())
        #expect(q.seenSince == 1_793_095_200)
        #expect(q.seenUntil == nil)
        #expect(q.sort == .firstSeenAscending)
        let bounded = await invoke(
            [
                "log-traffic", "-b", "2026-10-27 00:00:00", "-e", "2026-10-28 00:00:00", "--outcome", "denied", "--rule", "r1", "--min-bytes", "5", "--process",
                "curl", "--host", "example"
            ], service: s)
        #expect(bounded.out.split(separator: "\n").count == 1, "\(bounded.out)")
        let b = try #require(s.lastQuery())
        #expect(b.seenUntil == nil, "the end date is applied to the last time seen by the CLI, not sent as a first-seen bound")
        #expect(b.outcome == .denied)
        #expect(b.ruleID == "r1")
        #expect(b.minTotalBytes == 5)
        #expect(b.process == nil && b.hostContains == nil, "the CLI matches the texts itself: the service wants a whole path")
        let v62 = await invoke(["log-traffic", "-b", "2026-10-27", "--limit", "3"], service: s)
        let limited = v62
        #expect(limited.out.split(separator: "\n").count == 3)
        let j = await invoke(["log-traffic", "-b", "2026-10-27", "-j"], service: s)
        #expect(try WireCoding.decoder.decode([TrafficConnectionRow].self, from: Data(j.out.utf8)).count == 7)
        #expect(r.out.contains("(open)"))
        for bad in [
            ["-b", "yesterday"], ["-e", "2026-01-01 00:00:00", "-b", "2026-02-01 00:00:00"], ["-s", "-e", "2026-01-01"], ["--limit", "0", "-b", "2026-01-01"]
        ] {
            let v63 = await invoke(["log-traffic"] + bad, service: s).status
            #expect(v63 == 2, "\(bad)")
        }
    }

    @Test("log traffic ranking and stream")
    func logTrafficRankingAndStream() async throws {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let s = service()
        s.ranks = [Wire.make(["name": "/usr/bin/curl", "totals": Wire.totals(2048, 100, 5, 4, 1)] as [String: Any]) as TrafficRank]
        let top = await invoke(["log-traffic", "--top", "process", "--limit", "5", "-b", "2026-10-27 12:00:00"], service: s, now: now)
        #expect(top.out.contains("/usr/bin/curl") && top.out.contains("2.0 KiB"), "\(top.out)")
        #expect(s.topQueries.last?.dimension == .process)
        #expect(s.topQueries.last?.limit == 5)
        #expect(s.topQueries.last?.windowSeconds == Int64(1_793_200_000 - 1_793_102_400))
        let v64 = await invoke(["log-traffic", "--top", "color"], service: s).status
        #expect(v64 == 2)

        s.rows = [Wire.row("c1", first: 1_793_199_990, last: 1_793_199_995, bytesIn: 10)]
        let sleeps = SleepLog()
        let out = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, sleeps: sleeps)
        sleeps.onSleep = { n in if n == 1 { s.rows[0] = Wire.row("c1", first: 1_793_199_990, last: 1_793_199_999, bytesIn: 500) } }
        let status = await CLI.run(["log-traffic", "-s", "--count", "3"], env: env)
        #expect(status == 0)
        #expect(out.text.split(separator: "\n").count == 2, "printed once, then again when its bytes changed, then not again: \(out.text)")
    }

    /// BUG-CLI-06: `--end-date` means last seen before the time, as its help says. A connection that started before the end and was
    /// still active after it is left out; one that ended before it stays.
    @Test("end date means last seen before")
    func endDateMeansLastSeenBefore() async throws {
        let s = service()
        let end: Int64 = 1_793_145_600  // 2026-10-28 00:00:00 UTC
        s.rows = [
            Wire.row("early", host: "early.example", first: end - 3600, last: end - 60),
            Wire.row("spanning", host: "spanning.example", first: end - 600, last: end + 600),
            Wire.row("late", host: "late.example", first: end + 10, last: end + 20)
        ]
        let r = await invoke(["log-traffic", "-b", "2026-10-27 00:00:00", "-e", "2026-10-28 00:00:00"], service: s)
        #expect(r.status == 0, "\(r.err)")
        #expect(r.out.contains("early.example:443"), "\(r.out)")
        #expect(!(r.out.contains("spanning.example") || r.out.contains("late.example")), "\(r.out)")
        let last = try #require(s.lastQuery())
        #expect(last.seenUntil == nil)
    }

    /// BUG-CLI-03: a stream with an old `--begin-date` still shows a connection that starts after 500 older ones. The newest activity
    /// is asked for first, so the new connection is on the first page.
    @Test("stream shows a new connection behind older ones")
    func streamShowsANewConnectionBehindOlderOnes() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let s = service()
        let base: Int64 = 1_793_110_000
        s.rows = (0..<600).map { (i: Int) -> TrafficConnectionRow in
            Wire.row("old\(i)", host: "old\(i).example", first: base + Int64(i), last: base + Int64(i))
        }
        let sleeps = SleepLog()
        let out = BufferSink()
        let env = makeEnvironment(s, now: now, out: out, sleeps: sleeps)
        sleeps.onSleep = { n in
            if n == 1 { s.rows.append(Wire.row("fresh", host: "fresh.example", first: 1_793_199_990, last: 1_793_199_995)) }
        }
        let status = await CLI.run(["log-traffic", "-s", "-b", "2026-10-27 12:00:00", "--count", "2"], env: env)
        #expect(status == 0)
        #expect(out.text.split(separator: "\n").count == 601, "600 older connections, then only the new one")
        #expect(out.text.contains("fresh.example:443"), "\(out.text)")
    }

    @Test("log traffic matches a part of a program's path, of a host name or of an address, as its help says")
    func logTrafficMatchesAPartOfTheText() async {
        let s = service()
        s.rows = [
            Wire.row("c1", first: 1_793_100_000, last: 1_793_100_050),
            Wire.row("c2", process: "/usr/bin/ssh", host: "other.test", first: 1_793_100_000, last: 1_793_100_050)
        ]
        s.rows[1].remoteAddress = "198.51.100.7"
        s.destinations = [
            TrafficDestinationRow(
                process: "/usr/bin/curl", host: "example.com", firstSeen: 1, lastSeen: 2, connections: 1, allowed: 1, denied: 0, bytesIn: 0, bytesOut: 0,
                ruleID: nil, remoteAddress: "93.184.216.34")
        ]
        for filter in [["--process", "CURL"], ["--host", "93.184"], ["--host", "Example"]] {
            for mode in [["-b", "2026-10-27"], ["--destinations"]] {
                let r = await invoke(["log-traffic"] + mode + filter, service: s)
                #expect(r.out.contains("/usr/bin/curl") && !r.out.contains("/usr/bin/ssh"), "\(mode + filter): \(r.out) \(r.err)")
            }
        }
        s.ranks = [Wire.make(["name": "/usr/bin/curl", "totals": Wire.totals(1, 1, 1, 1, 0)] as [String: Any]) as TrafficRank]
        let empty: [String: Any] = [
            "windowSeconds": 3600, "groupBy": "location", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true
        ]
        s.geo = Wire.make(empty) as TrafficGeoSummary
        _ = await invoke(["log-traffic", "--geo", "--process", "curl"], service: s)
        #expect(s.geoQueries.last?.process == "/usr/bin/curl", "the map summary is counted by the service, which knows whole paths only")
    }

    @Test("a stream shows what happened between two polls that lie further apart than it looks back")
    func aStreamMissesNothingBetweenPolls() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        for command in [["log", "-l", "1m"], ["log-traffic"]] {
            let s = service()
            let sleeps = SleepLog()
            let out = BufferSink()
            var env = makeEnvironment(s, now: now, out: out, sleeps: sleeps)
            env.now = { now.addingTimeInterval(sleeps.intervals.reduce(0, +)) }
            // A short connection just after the first poll; the second poll comes five minutes later.
            sleeps.onSleep = { n in
                guard n == 1 else { return }
                s.records = [Wire.record("f", path: "/a", host: "short.example", verdict: .allowed, rule: nil, at: now.addingTimeInterval(5))]
                s.rows = [Wire.row("f", host: "short.example", first: 1_793_200_005, last: 1_793_200_006, closed: 1_793_200_006)]
            }
            let status = await CLI.run(command + ["-s", "--interval", "300", "--count", "2"], env: env)
            #expect(status == 0)
            #expect(out.text.contains("short.example"), "\(command): \(out.text)")
        }
    }

    @Test("a stream ends with a failure once its output cannot be written")
    func aStreamEndsWhenItsOutputFails() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let s = service()
        s.records = [Wire.record("f", path: "/a", host: "a.example", verdict: .allowed, rule: nil, at: now.addingTimeInterval(-5))]
        s.rows = [Wire.row("f", first: 1_793_199_990, last: 1_793_199_995)]
        s.dnsEntries = [Wire.dnsEntry(1, "a.example")]
        for command in ["log", "log-traffic", "dns-log"] {
            let sleeps = SleepLog()
            let err = BufferSink()
            var env = makeEnvironment(s, now: now, err: err, sleeps: sleeps)
            env.stdout = FailedSink()
            let status = await CLI.run([command, "-s", "--count", "4"], env: env)
            #expect(status == 1 && err.text.contains("the output is not complete"), "\(command): \(status) \(err.text)")
            #expect(sleeps.intervals.isEmpty, "\(command) went on polling: \(sleeps.intervals)")
        }
    }

    @Test("a program's path cannot add, hide or rewrite a line of the text output")
    func aPathCannotForgeALine() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let path = "/tmp/a\n2026-10-27  allowed  /bin/safe\r\u{1b}[2K\u{202E}x"
        let s = service()
        s.records = [Wire.record("f", path: path, host: "a.example", verdict: .denied, rule: nil, at: now.addingTimeInterval(-5))]
        s.rows = [Wire.row("f", process: path, first: 1_793_199_990, last: 1_793_199_995)]
        s.destinations = [
            TrafficDestinationRow(
                process: path, host: "a.example", firstSeen: 1, lastSeen: 2, connections: 1, allowed: 1, denied: 0, bytesIn: 0, bytesOut: 0,
                ruleID: nil, remoteAddress: nil)
        ]
        s.ranks = [Wire.make(["name": path, "totals": Wire.totals(1, 1, 1, 1, 0)] as [String: Any]) as TrafficRank]
        let commands = [["log"], ["log-traffic", "-b", "2026-10-27"], ["log-traffic", "--destinations"], ["log-traffic", "--top", "process"]]
        for command in commands {
            let out = await invoke(command, service: s, now: now).out
            let lines = command.contains("--top") ? 2 : 1
            #expect(out.split(whereSeparator: \.isNewline).count == lines, "\(command): \(out.debugDescription)")
            #expect(!out.unicodeScalars.contains { $0 == "\u{1b}" || $0 == "\r" || $0 == "\u{202E}" }, "\(command): \(out.debugDescription)")
        }
    }

    /// BUG-CLI-04: the totals and `--top` do not use the list filters, so those options are refused rather than ignored.
    @Test("totals and ranking refuse the options they ignore")
    func totalsAndRankingRefuseTheOptionsTheyIgnore() async {
        let s = service()
        let refused: [[String]] = [
            ["log-traffic", "--top", "host", "--process", "Safari"], ["log-traffic", "--top", "process", "--min-bytes", "5", "-b", "2026-10-27"],
            ["log-traffic", "--top", "process", "-s", "-b", "2026-10-27"], ["log-traffic", "--outcome", "denied"],
            ["log-traffic", "--limit", "5"], ["log-traffic", "-e", "2026-10-28 00:00:00"], ["log-traffic", "--group-by", "country"]
        ]
        for args in refused {
            let r = await invoke(args, service: s)
            #expect(r.status == 2, "\(args): \(r.err)")
            #expect(r.err.contains("does not apply") || r.err.contains("needs --geo"), "\(r.err)")
        }
        #expect(s.topQueries.isEmpty && s.queries.isEmpty && s.calls.isEmpty)
        let ranked = await invoke(["log-traffic", "--top", "process", "--limit", "5", "-b", "2026-10-27"], service: s)
        #expect(ranked.status == 0, "\(ranked.err)")
        #expect(s.topQueries.last?.limit == 5)
    }

    /// `log-traffic --geo` prints the service's map summary, one row per place or per country, and sends the process and outcome
    /// filters and the window. Without a geolocation database the note goes to standard error.
    @Test("geo summary prints places and sends its query")
    func geoSummaryPrintsPlacesAndSendsItsQuery() async throws {
        let s = service()
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        let groups: [[String: Any]] = [
            [
                "key": "DE|Brandenburg|Potsdam", "location": ["kind": "located", "countryCode": "DE", "region": "Brandenburg", "city": "Potsdam"],
                "connections": 4, "activeConnections": 1, "allowed": 3, "denied": 1, "bytesIn": 2048, "bytesOut": 100, "lastSeen": 1_793_199_000
            ],
            [
                "key": "local", "location": ["kind": "localNetwork"], "connections": 2, "activeConnections": 0, "allowed": 2, "denied": 0,
                "bytesIn": 10, "bytesOut": 10, "lastSeen": 1_793_198_000
            ]
        ]
        let summary: [String: Any] = [
            "windowSeconds": 7200, "groupBy": "location", "groups": groups, "totalConnections": 6, "truncated": false,
            "databaseAvailable": false, "attribution": "Geo data: test"
        ]
        s.geo = Wire.make(summary) as TrafficGeoSummary
        let r = await invoke(
            ["log-traffic", "--geo", "--outcome", "allowed", "--process", "curl", "-b", "2026-10-27 12:00:00"], service: s, now: now)
        #expect(r.status == 0, "\(r.err)")
        #expect(r.out.contains("Potsdam, Brandenburg, DE") && r.out.contains("Local network"), "\(r.out)")
        #expect(r.out.contains("6 connections in the last 7200 seconds.") && r.out.contains("Geo data: test"), "\(r.out)")
        #expect(r.err.contains("no geolocation database"), "\(r.err)")
        let q = try #require(s.geoQueries.last)
        #expect(q.windowSeconds == Int64(1_793_200_000 - 1_793_102_400))
        #expect(q.groupBy == .location)
        #expect(q.outcome == .allowed)
        #expect(q.process == "curl")
        #expect(q.limit == 500)
        let country = await invoke(["log-traffic", "--geo", "--group-by", "country", "--json"], service: s, now: now)
        #expect(country.status == 0, "\(country.err)")
        let countryQuery = try #require(s.geoQueries.last)
        #expect(countryQuery.windowSeconds == 3600, "the last hour by default")
        let countryQueryAgain = try #require(s.geoQueries.last)
        #expect(countryQueryAgain.groupBy == .country)
        #expect(country.out.contains("\"groupBy\""), "\(country.out)")
        let none: [String: Any] = [
            "windowSeconds": 3600, "groupBy": "location", "groups": [] as [Any], "totalConnections": 0, "truncated": false, "databaseAvailable": true
        ]
        s.geo = Wire.make(none) as TrafficGeoSummary
        let empty = await invoke(["log-traffic", "--geo"], service: s, now: now)
        #expect(empty.out.contains("No connections in this window."), "\(empty.out)")
        for bad in [
            ["--geo", "--host", "example"], ["--geo", "--top", "process"], ["--geo", "--stream"], ["--geo", "--limit", "5000"],
            ["--geo", "--group-by", "city"], ["--geo", "-b", "1020-01-01"], ["--geo", "--interval", "5"]
        ] {
            let v = await invoke(["log-traffic"] + bad, service: s, now: now).status
            #expect(v == 2, "\(bad)")
        }
    }
}
