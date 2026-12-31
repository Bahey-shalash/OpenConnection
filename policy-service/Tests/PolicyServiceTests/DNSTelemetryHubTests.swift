import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PolicyWireTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DNSPush] = []
    func add(_ data: Data) {
        if let v = try? WireCoding.decoder.decode(DNSPush.self, from: data) {
            lock.lock()
            items.append(v)
            lock.unlock()
        }
    }
    var pushes: [DNSPush] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}
private extension DNSTelemetryHub {
    var lastSequenceAfterClear: UInt64 { lastLogSequence }
}

/// The DNS dashboard and log hub: its ring buffer, filters, push subscribers, on-demand logging and shipped defaults.
struct DNSTelemetryHubTests {
    private let me = geteuid()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func record(
        _ name: String, _ outcome: DNSLogOutcome = .answered, at: Date? = nil, resolver: String? = "9.9.9.9:853", role: DNSResolverRole = .primary,
        proto: DNSResolverTransport? = .tls
    ) -> DNSLogRecord {
        DNSLogRecord(
            time: at ?? t0, name: name, queryType: "A", outcome: outcome, resolverRole: role, resolver: resolver, dnsProtocol: proto, responseCode: 0,
            answerSummary: "A 192.0.2.1", latencyMilliseconds: 12)
    }

    private func hub(capacity: Int = 100, clock: MutableClock? = nil) -> DNSTelemetryHub {
        let c = clock ?? MutableClock(t0)
        return DNSTelemetryHub(capacity: capacity, clock: c.clock)
    }

    private func mine(_ records: [DNSLogRecord], user: UInt32? = nil) -> [(record: DNSLogRecord, process: DNSProcessInfo?)] {
        records.map { ($0, DNSProcessInfo(path: "/usr/bin/curl", userID: user ?? me)) }
    }

    @Test("the ring is bounded, keeps order and reports what was missed")
    func ringIsBoundedKeepsOrderAndReportsWhatWasMissed() async {
        let h = hub(capacity: 5)
        await h.ingest(mine((1...12).map { record("host\($0).example") }))
        #expect(h.entryCount == 5)
        #expect(h.lastLogSequence == 12)
        let all = try! h.query(DNSLogFilter(), limit: 100, viewer: me, includeOthers: false)
        #expect(all.entries.map(\.sequence) == [8, 9, 10, 11, 12])
        #expect(all.entries.first?.name == "host8.example")
        #expect(all.capacity == 5)
        #expect(all.lastSequence == 12)
        // newest N without a cursor, ascending
        let two = try! h.query(DNSLogFilter(), limit: 2, viewer: me, includeOthers: false)
        #expect(two.entries.map(\.sequence) == [11, 12])
        // oldest N after a cursor, with the gap reported
        var after = DNSLogFilter()
        after.afterSequence = 3
        let catchUp = try! h.query(after, limit: 2, viewer: me, includeOthers: false)
        #expect(catchUp.entries.map(\.sequence) == [8, 9])
        #expect(catchUp.missed == 4)
        after.afterSequence = 10
        let tail = try! h.query(after, limit: 10, viewer: me, includeOthers: false)
        #expect(tail.entries.map(\.sequence) == [11, 12])
        #expect(tail.missed == 0)
        after.afterSequence = 12
        #expect(try! h.query(after, limit: 10, viewer: me, includeOthers: false).entries.isEmpty)
        h.clear()
        #expect(h.entryCount == 0)
        #expect(h.lastSequenceAfterClear == 12)
    }

    /// The number is the client's, and one more than the largest used to stop the service.
    @Test("a log query after the largest number there is finds nothing and missed nothing")
    func queryAfterTheLargestSequence() throws {
        let h = DNSTelemetryHub()
        var after = DNSLogFilter()
        after.afterSequence = .max
        let result = try h.query(after, limit: 10, viewer: me, includeOthers: false)
        #expect(result.entries.isEmpty)
        #expect(result.missed == 0)
    }

    @Test("each filter of a log query narrows the entries")
    func filters() async throws {
        let h = hub(clock: MutableClock(t0.addingTimeInterval(100)))
        await h.ingest([
            (record("www.example.com", .answered, at: t0), DNSProcessInfo(path: "/usr/bin/curl", userID: me)),
            (
                record("api.example.org", .timeout, at: t0.addingTimeInterval(10), resolver: "1.1.1.1:53", role: .secondary, proto: .udp),
                DNSProcessInfo(path: "/Applications/Safari.app/Contents/MacOS/Safari", userID: me)
            ),
            (
                record("printer.lan", .answered, at: t0.addingTimeInterval(20), resolver: "192.168.1.1:53", role: .exception, proto: .udp),
                DNSProcessInfo(path: "/usr/bin/curl", userID: me)
            ),
            (record("bad.example", .serverFailure, at: t0.addingTimeInterval(30)), DNSProcessInfo(path: "/usr/bin/dig", userID: me)),
            (record("big.example", .truncated, at: t0.addingTimeInterval(30)), DNSProcessInfo(path: "/usr/bin/dig", userID: me))
        ])
        func names(_ change: (inout DNSLogFilter) -> Void) throws -> [String] {
            var f = DNSLogFilter()
            change(&f)
            return try h.query(f, limit: 100, viewer: me, includeOthers: false).entries.map(\.name)
        }
        #expect(try names { $0.nameContains = "EXAMPLE.COM" } == ["www.example.com"])
        #expect(try names { $0.processContains = "safari" } == ["api.example.org"])
        #expect(try names { $0.resolverContains = "exception" } == ["printer.lan"])
        #expect(try names { $0.resolverContains = "udp" } == ["api.example.org", "printer.lan"])
        #expect(try names { $0.resolverContains = "1.1.1.1" } == ["api.example.org"])
        #expect(try names { $0.outcome = .timeout } == ["api.example.org"])
        #expect(try names { $0.errorsOnly = true } == ["api.example.org", "bad.example"])
        #expect(
            try names {
                $0.since = self.t0.addingTimeInterval(15)
                $0.until = self.t0.addingTimeInterval(25)
            } == ["printer.lan"])
        #expect(
            try names {
                $0.nameContains = "example"
                $0.errorsOnly = true
                $0.processContains = "dig"
            } == ["bad.example"])
        #expect(try h.query(DNSLogFilter(), limit: 1000, viewer: me, includeOthers: false).entries.count == 5)
        for bad in [0, -1, 1001] { #expect(throws: (any Error).self) { try h.query(DNSLogFilter(), limit: bad, viewer: me, includeOthers: false) } }
    }

    @Test("records are sanitised and time cannot be forged")
    func recordsAreSanitisedAndTimeCannotBeForged() async {
        let clock = MutableClock(t0)
        let h = hub(clock: clock)
        var r = record("evil\nname.example")
        r.message = String(repeating: "m", count: 1000)
        r.answerSummary = "ok\u{7}bell"
        r.time = t0.addingTimeInterval(86_400)  // the future
        var old = record("old.example")
        old.time = t0.addingTimeInterval(-86_400)
        var badLatency = record("lat.example")
        badLatency.latencyMilliseconds = .infinity
        var tooLong = record(String(repeating: "a", count: 2_000))
        tooLong.queryType = "A"
        let empty = record("")
        let ack = await h.ingest(mine([r, old, badLatency, tooLong, empty]))
        #expect(ack.accepted == 3)
        #expect(h.rejectedRecords == 2)
        let got = try! h.query(DNSLogFilter(), limit: 10, viewer: me, includeOthers: false).entries
        #expect(got[0].name == "evil?name.example")
        #expect(got[0].message?.count == 300)
        #expect(got[0].answerSummary == "ok?bell")
        #expect(got[0].time == t0, "future time is clamped to the service clock")
        #expect(got[1].time == t0.addingTimeInterval(-3_600), "ancient time is clamped to an hour ago")
        #expect(got[2].latencyMilliseconds == nil)
    }

    @Test("a name full of odd bytes is logged with its domain")
    func aNameFullOfOddBytesIsLoggedWithItsDomain() async throws {
        let h = hub()
        let name = String(repeating: "\\001", count: 63) + ".tracker.example"
        await h.ingest(mine([record(name)]))
        #expect(try h.query(DNSLogFilter(), limit: 10, viewer: me, includeOthers: false).entries.map(\.name) == [name])
    }

    @Test("viewers see only their own entries unless allowed to see others")
    func viewersSeeOnlyTheirOwnEntriesUnlessAllowedToSeeOthers() async {
        let h = hub()
        await h.ingest([
            (record("mine.example"), DNSProcessInfo(path: "/usr/bin/curl", userID: 501)),
            (record("theirs.example"), DNSProcessInfo(path: "/usr/bin/curl", userID: 502)),
            (record("nobody.example"), nil)
        ])
        func names(_ viewer: UInt32, others: Bool) -> [String] {
            try! h.query(DNSLogFilter(), limit: 10, viewer: viewer, includeOthers: others).entries.map(\.name)
        }
        #expect(names(501, others: false) == ["mine.example"])
        #expect(names(502, others: false) == ["theirs.example"])
        #expect(names(777, others: false) == [])
        #expect(names(501, others: true) == ["mine.example", "theirs.example", "nobody.example"])
    }

    @Test("the entries of system accounts are for administrators, in queries and pushes, whatever is hidden of people")
    func systemAccountsAreForAdministrators() async throws {
        let h = hub()
        let (admin, user) = (Recorder(), Recorder())
        let principal = AgentPrincipal(userID: 501, sessionID: "s1")
        _ = h.subscribe(principal: principal, interest: DNSSubscription(), othersAllowed: false, systemAccounts: true, deliver: admin.add)
        _ = h.subscribe(principal: principal, interest: DNSSubscription(), othersAllowed: false, deliver: user.add)
        await h.ingest([
            (record("mine.example"), DNSProcessInfo(path: "/usr/bin/curl", userID: 501)), (record("root.example"), DNSProcessInfo(path: "/x", userID: 0)),
            (record("theirs.example"), DNSProcessInfo(path: "/x", userID: 502)), (record("nobody.example"), nil)
        ])
        let asked = try h.query(DNSLogFilter(), limit: 10, viewer: 501, includeOthers: false, systemAccounts: true)
        #expect(asked.entries.map(\.name) == ["mine.example", "root.example"])
        #expect(asked.entries.map(\.userID) == [501, 0])
        #expect(admin.pushes.flatMap(\.entries).map(\.name) == ["mine.example", "root.example"])
        #expect(user.pushes.flatMap(\.entries).map(\.name) == ["mine.example"])
    }

    @Test("subscribers get only what they may and see gaps and metrics")
    func subscribersGetOnlyWhatTheyMayAndSeeGapsAndMetrics() async {
        let h = hub()
        let own = Recorder()
        let admin = Recorder()
        let metricsOnly = Recorder()
        let p501 = AgentPrincipal(userID: 501, sessionID: "s1")
        let p502 = AgentPrincipal(userID: 502, sessionID: "s2")
        let a = h.subscribe(principal: p501, interest: DNSSubscription(), othersAllowed: false, deliver: own.add)
        _ = h.subscribe(principal: p502, interest: DNSSubscription(), othersAllowed: true, deliver: admin.add)
        _ = h.subscribe(principal: p501, interest: DNSSubscription(metrics: true, log: false), othersAllowed: true, deliver: metricsOnly.add)
        await h.ingest([(record("a.example"), DNSProcessInfo(path: "/x", userID: 501)), (record("b.example"), DNSProcessInfo(path: "/x", userID: 502))])
        // 502's subscriber asked for others, but the hub's setting provider says they are hidden: the safe default.
        #expect(own.pushes.flatMap(\.entries).map(\.name) == ["a.example"])
        #expect(admin.pushes.flatMap(\.entries).map(\.name) == ["b.example"], "others stay hidden while the setting says so")
        #expect(metricsOnly.pushes.isEmpty)
        h.setOthersHiddenProvider { false }
        await h.ingest([(record("c.example"), DNSProcessInfo(path: "/x", userID: 501))])
        #expect(admin.pushes.flatMap(\.entries).map(\.name) == ["b.example", "c.example"])
        let last = own.pushes.last!
        #expect(last.previousLogSequence == 2)
        #expect(last.lastLogSequence == 3)
        #expect(own.pushes.map(\.sequence) == own.pushes.map(\.sequence).sorted())
        // a metrics report goes to metric subscribers, whole and aggregate only
        let report = DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: t0, queryCount: 3))
        let ack = await h.ingestMetrics(report)
        #expect(ack.loggingActive)
        #expect(metricsOnly.pushes.last?.metrics?.report?.summaryMetrics.queryCount == 3)
        #expect(metricsOnly.pushes.last?.entries.isEmpty ?? false)
        #expect(own.pushes.last?.metrics != nil)
        h.unsubscribe(a)
        let before = own.pushes.count
        await h.ingest([(record("d.example"), DNSProcessInfo(path: "/x", userID: 501))])
        #expect(own.pushes.count == before)
        #expect(h.subscriberCount == 2)
    }

    @Test("logging is on demand and metrics go stale")
    func loggingIsOnDemandAndMetricsGoStale() async {
        let clock = MutableClock(t0)
        let h = hub(clock: clock)
        #expect(!h.loggingActive)
        var snapshot = h.metricsSnapshot()
        #expect(snapshot.report == nil)
        #expect(snapshot.stale)
        let ack0 = await h.ingestMetrics(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: t0)))
        #expect(!ack0.loggingActive, "nobody is watching")
        snapshot = h.metricsSnapshot()
        #expect(!snapshot.stale)
        #expect(snapshot.receivedAt == t0)
        clock.advance(31)
        #expect(h.metricsSnapshot().stale)
        // a log query keeps production on for two minutes
        _ = try! h.query(DNSLogFilter(), limit: 1, viewer: me, includeOthers: false)
        #expect(h.loggingActive)
        clock.advance(119)
        #expect(h.loggingActive)
        clock.advance(2)
        #expect(!h.loggingActive)
        // a log subscriber keeps it on for as long as it is connected
        let id = h.subscribe(principal: AgentPrincipal(userID: me, sessionID: "s"), interest: DNSSubscription(), othersAllowed: false) { _ in }
        clock.advance(1_000)
        #expect(h.loggingActive)
        let ack1 = await h.ingest(mine([record("x.example")]))
        #expect(ack1.loggingActive)
        h.unsubscribe(id)
        #expect(!h.loggingActive)
        // metrics-only subscribers do not turn logging on
        _ = h.subscribe(principal: AgentPrincipal(userID: me, sessionID: "s"), interest: DNSSubscription(metrics: true, log: false), othersAllowed: false) {
            _ in
        }
        #expect(!h.loggingActive)
    }

    /// Pins invariants.md X42: metrics go stale after 30 s, logging stays on 120 s after a query, and the query limit is 1 to 1,000.
    @Test("the shipped defaults keep metrics fresh 30 s, logging on 120 s and the query limit between 1 and 1,000")
    func defaults() async throws {
        let clock = MutableClock()
        let hub = DNSTelemetryHub(clock: clock.clock)
        #expect(hub.staleAfter == 30)
        #expect(hub.loggingKeepAlive == 120)
        for limit in [0, 1_001] {
            #expect(throws: ServiceReplyError.invalid("Limit must be 1...1000"), "\(limit)") {
                try hub.query(DNSLogFilter(), limit: limit, viewer: 501, includeOthers: false)
            }
        }
        #expect(!hub.loggingActive, "nobody asked and nobody is subscribed")
        _ = try hub.query(DNSLogFilter(), limit: 1, viewer: 501, includeOthers: false)
        _ = try hub.query(DNSLogFilter(), limit: 1_000, viewer: 501, includeOthers: false)
        clock.advance(119)
        #expect(hub.loggingActive)
        clock.advance(1)
        #expect(!hub.loggingActive, "120 s after the last query")
        _ = await hub.ingestMetrics(WireGoldenFixtures.metricsReport)
        clock.advance(30)
        #expect(!hub.metricsSnapshot().stale, "30 s is not yet stale")
        clock.advance(1)
        #expect(hub.metricsSnapshot().stale)
    }

    /// The numbers of a proxy that had stopped counted as live for as long as the clock was behind the last report.
    @Test("a report from before the clock was set back is old, and a small correction of the clock changes nothing")
    func aReportFromBeforeTheClockWasSetBackIsOld() async {
        let (corrected, setBack) = (MutableClock(), MutableClock())
        for (clock, seconds, isOld) in [(corrected, -5.0, false), (setBack, -3_600, true)] {
            let hub = DNSTelemetryHub(clock: clock.clock)
            _ = await hub.ingestMetrics(WireGoldenFixtures.metricsReport)
            clock.advance(seconds)
            #expect(hub.metricsSnapshot().stale == isOld, "\(seconds) s")
        }
    }

    @Test("the hub keeps the rule and group only for blocked entries")
    func hubKeepsRuleAndGroupOnlyForBlockedEntries() async throws {
        let hub = DNSTelemetryHub(capacity: 10)
        let info = DNSProcessInfo(path: "/usr/bin/curl", userID: me)
        let blocked = DNSLogRecord(
            time: Date(), name: "t.example", queryType: "A", outcome: .blocked, route: .base, responseCode: 0, answerSummary: "A 0.0.0.0", message: "blocked",
            ruleID: "r1", groupID: "g1")
        let answered = DNSLogRecord(time: Date(), name: "ok.example", queryType: "A", outcome: .answered, ruleID: "smuggled", groupID: "smuggled")
        await hub.ingest([(blocked, info), (answered, info)])
        let result = try hub.query(DNSLogFilter(), limit: 10, viewer: me, includeOthers: false)
        #expect(result.entries.map(\.ruleID) == ["r1", nil])
        #expect(result.entries.map(\.groupID) == ["g1", nil])
        var filter = DNSLogFilter()
        filter.outcome = .blocked
        #expect(try hub.query(filter, limit: 10, viewer: me, includeOthers: false).entries.map(\.name) == ["t.example"])
        filter = DNSLogFilter()
        filter.errorsOnly = true
        #expect(try hub.query(filter, limit: 10, viewer: me, includeOthers: false).entries.isEmpty, "a blocked query is not an error")
    }
}
