import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// The streams of `log`, `log-traffic` and `dns-log`: what each poll asks for and prints, and when a stream ends.
extension LogCommandsTests {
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

    @Test("a stream says so when more connections changed since the last poll than --limit prints")
    func aStreamSaysWhenItLeavesConnectionsOut() async {
        let now = Date(timeIntervalSince1970: 1_793_200_000)
        for begin in [[], ["-b", "2026-10-27 12:00:00"]] {
            let s = service()
            // Three connections older than the last minute, which a stream with --begin-date prints at its start.
            s.rows = (0..<3).map { (i: Int) in Wire.row("old\(i)", host: "old\(i).example", first: 1_793_190_000, last: 1_793_190_000) }
            let sleeps = SleepLog()
            let out = BufferSink()
            let err = BufferSink()
            let env = makeEnvironment(s, now: now, out: out, err: err, sleeps: sleeps)
            sleeps.onSleep = { n in
                guard n == 2 else { return }
                s.rows += (0..<5).map { (i: Int) in Wire.row("new\(i)", host: "new\(i).example", first: 1_793_199_990, last: 1_793_199_995) }
            }
            let status = await CLI.run(["log-traffic", "-s", "--limit", "3", "--count", "3"] + begin, env: env)
            #expect(status == 0)
            #expect(out.text.split(separator: "\n").count == (begin.isEmpty ? 3 : 6), "\(out.text)")
            #expect(err.text.components(separatedBy: "left out").count == 2, "said once, for the poll that lost some: \(err.text)")
        }
    }

    /// A busy Mac keeps more connections than one reply can carry, so the log reads them in pages.
    @Test("log lists a history of many thousand connections")
    func logListsManyThousandConnections() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let s = service()
        s.rows = (0..<12_345).map { (i: Int) -> TrafficConnectionRow in
            let time = 1_799_980_000 + Int64(i)
            return Wire.row("f\(i)", host: "h\(i % 7).example", outcome: i % 5 == 0 ? "denied" : "allowed", first: time, last: time)
        }
        let all = await invoke(["log", "-l", "1d", "-j"], service: s, now: now)
        #expect(all.status == 0, "\(all.err)")
        let entries = try WireCoding.decoder.decode([LogCommands.LogEntry].self, from: Data(all.out.utf8))
        #expect(entries.count == 12_345)
        #expect(entries.first?.flowID == "f0" && entries.last?.flowID == "f12344")
        #expect(s.queries.allSatisfy { $0.limit <= 1_000 }, "more than the service answers")
        let denied = await invoke(["log", "-l", "1d", "--outcome", "denied", "--host", "h0."], service: s, now: now)
        #expect(denied.out.split(separator: "\n").count == (0..<12_345).filter { $0 % 35 == 0 }.count)
        let stream = await invoke(["log", "-s", "--count", "2", "-l", "1d"], service: s, now: now)
        #expect(stream.out.split(separator: "\n").count == 12_345, "each connection once")
    }

    @Test("a ranking lists the rules and programs that were only refused, behind those with traffic")
    func aRankingListsWhatWasOnlyRefused() async {
        let s = service()
        s.ranks = [
            Wire.make(["name": "blocking-rule", "totals": Wire.totals(0, 0, 40, 0, 40)] as [String: Any]),
            Wire.make(["name": "allowing-rule", "totals": Wire.totals(2048, 100, 5, 5, 0)] as [String: Any])
        ]
        let both = await invoke(["log-traffic", "--top", "rule"], service: s).out.split(separator: "\n")
        #expect(both.count == 3, "\(both)")
        #expect(both.dropFirst().first?.contains("allowing-rule") == true && both.last?.contains("blocking-rule") == true, "\(both)")
        let one = await invoke(["log-traffic", "--top", "rule", "--limit", "1"], service: s).out
        #expect(one.contains("allowing-rule") && !one.contains("blocking-rule"), "\(one)")
    }

    /// A full store drops thousands of its oldest connections at once, which moves all the others towards the front of the list.
    @Test("a list read in pages skips nothing when the oldest connections are dropped meanwhile")
    func nothingIsSkippedWhenTheOldestAreDropped() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for command in [["log", "-l", "1d"], ["log-traffic", "-b", "2027-01-01 00:00:00", "--limit", "100000"]] {
            let s = service()
            s.rows = (0..<3_000).map { (i: Int) -> TrafficConnectionRow in
                let time = 1_799_990_000 + Int64(i / 3)
                return Wire.row("f\(10_000 + i)", host: "h\(i).example", first: time, last: time)
            }
            s.afterQuery = { n in if n == 2 { s.rows.removeFirst(700) } }
            let out = await invoke(command, service: s, now: now)
            let lines = out.out.split(separator: "\n")
            #expect(lines.count == 3_000 && Set(lines).count == 3_000, "\(command): \(lines.count) \(out.err)")
        }
    }

    @Test("a ranking says how many rows it can have")
    func aRankingNamesItsLimit() async {
        let s = service()
        let over = await invoke(["log-traffic", "--top", "host", "--limit", "1001"], service: s)
        #expect(over.status == 2 && over.err.contains("--limit for --top is at most 1000"), "\(over.err)")
        #expect(s.topQueries.isEmpty)
        #expect(await invoke(["log-traffic", "--top", "host", "--limit", "1000"], service: s).status == 0)
    }
}
