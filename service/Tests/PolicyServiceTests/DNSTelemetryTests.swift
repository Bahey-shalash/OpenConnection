import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

private final class FakeProcesses: DNSProcessResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [Data: DNSProcessInfo] = [:]
    func set(_ token: Data, _ info: DNSProcessInfo) {
        lock.lock()
        table[token] = info
        lock.unlock()
    }
    func resolve(_ token: Data) -> DNSProcessInfo? {
        lock.lock()
        defer { lock.unlock() }
        return table[token]
    }
}
private final class PushRecorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DNSPush] = []
    private let signal = EventSignal()
    func serviceDidChange(payload: Data) {}
    func dnsDidUpdate(payload: Data) {
        guard let value = try? WireCoding.decoder.decode(DNSPush.self, from: payload) else { return }
        lock.lock()
        stored.append(value)
        lock.unlock()
        signal.notify()
    }
    /// True once the pushes received satisfy `condition` (checked at every push), false after five seconds without.
    func waitFor(_ condition: @escaping @Sendable (PushRecorder) -> Bool) async -> Bool { await signal.wait { [unowned self] in condition(self) } }
    var pushes: [DNSPush] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    var entries: [DNSLogEntry] { pushes.flatMap(\.entries) }
}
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

final class DNSTelemetryTests: XCTestCase, @unchecked Sendable {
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

    // MARK: ring buffer

    func testRingIsBoundedKeepsOrderAndReportsWhatWasMissed() async {
        let h = hub(capacity: 5)
        await h.ingest(mine((1...12).map { record("host\($0).example") }))
        XCTAssertEqual(h.entryCount, 5)
        XCTAssertEqual(h.lastLogSequence, 12)
        let all = try! h.query(DNSLogFilter(), limit: 100, viewer: me, includeOthers: false)
        XCTAssertEqual(all.entries.map(\.sequence), [8, 9, 10, 11, 12])
        XCTAssertEqual(all.entries.first?.name, "host8.example")
        XCTAssertEqual(all.capacity, 5)
        XCTAssertEqual(all.lastSequence, 12)
        // newest N without a cursor, ascending
        let two = try! h.query(DNSLogFilter(), limit: 2, viewer: me, includeOthers: false)
        XCTAssertEqual(two.entries.map(\.sequence), [11, 12])
        // oldest N after a cursor, with the gap reported
        var after = DNSLogFilter()
        after.afterSequence = 3
        let catchUp = try! h.query(after, limit: 2, viewer: me, includeOthers: false)
        XCTAssertEqual(catchUp.entries.map(\.sequence), [8, 9])
        XCTAssertEqual(catchUp.missed, 4)
        after.afterSequence = 10
        let tail = try! h.query(after, limit: 10, viewer: me, includeOthers: false)
        XCTAssertEqual(tail.entries.map(\.sequence), [11, 12])
        XCTAssertEqual(tail.missed, 0)
        after.afterSequence = 12
        XCTAssertTrue(try! h.query(after, limit: 10, viewer: me, includeOthers: false).entries.isEmpty)
        h.clear()
        XCTAssertEqual(h.entryCount, 0)
        XCTAssertEqual(h.lastSequenceAfterClear, 12)
    }

    func testFilters() async throws {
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
        XCTAssertEqual(try names { $0.nameContains = "EXAMPLE.COM" }, ["www.example.com"])
        XCTAssertEqual(try names { $0.processContains = "safari" }, ["api.example.org"])
        XCTAssertEqual(try names { $0.resolverContains = "exception" }, ["printer.lan"])
        XCTAssertEqual(try names { $0.resolverContains = "udp" }, ["api.example.org", "printer.lan"])
        XCTAssertEqual(try names { $0.resolverContains = "1.1.1.1" }, ["api.example.org"])
        XCTAssertEqual(try names { $0.outcome = .timeout }, ["api.example.org"])
        XCTAssertEqual(try names { $0.errorsOnly = true }, ["api.example.org", "bad.example"])
        XCTAssertEqual(
            try names {
                $0.since = self.t0.addingTimeInterval(15)
                $0.until = self.t0.addingTimeInterval(25)
            }, ["printer.lan"])
        XCTAssertEqual(
            try names {
                $0.nameContains = "example"
                $0.errorsOnly = true
                $0.processContains = "dig"
            }, ["bad.example"])
        XCTAssertEqual(try h.query(DNSLogFilter(), limit: 1000, viewer: me, includeOthers: false).entries.count, 5)
        for bad in [0, -1, 1001] { XCTAssertThrowsError(try h.query(DNSLogFilter(), limit: bad, viewer: me, includeOthers: false)) }
    }

    func testRecordsAreSanitisedAndTimeCannotBeForged() async {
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
        XCTAssertEqual(ack.accepted, 3)
        XCTAssertEqual(h.rejectedRecords, 2)
        let got = try! h.query(DNSLogFilter(), limit: 10, viewer: me, includeOthers: false).entries
        XCTAssertEqual(got[0].name, "evil?name.example")
        XCTAssertEqual(got[0].message?.count, 300)
        XCTAssertEqual(got[0].answerSummary, "ok?bell")
        XCTAssertEqual(got[0].time, t0, "future time is clamped to the service clock")
        XCTAssertEqual(got[1].time, t0.addingTimeInterval(-3_600), "ancient time is clamped to an hour ago")
        XCTAssertNil(got[2].latencyMilliseconds)
    }

    // MARK: other users

    func testViewersSeeOnlyTheirOwnEntriesUnlessAllowedToSeeOthers() async {
        let h = hub()
        await h.ingest([
            (record("mine.example"), DNSProcessInfo(path: "/usr/bin/curl", userID: 501)),
            (record("theirs.example"), DNSProcessInfo(path: "/usr/bin/curl", userID: 502)),
            (record("nobody.example"), nil)
        ])
        func names(_ viewer: UInt32, others: Bool) -> [String] {
            try! h.query(DNSLogFilter(), limit: 10, viewer: viewer, includeOthers: others).entries.map(\.name)
        }
        XCTAssertEqual(names(501, others: false), ["mine.example"])
        XCTAssertEqual(names(502, others: false), ["theirs.example"])
        XCTAssertEqual(names(777, others: false), [])
        XCTAssertEqual(names(501, others: true), ["mine.example", "theirs.example", "nobody.example"])
    }

    // MARK: push

    func testSubscribersGetOnlyWhatTheyMayAndSeeGapsAndMetrics() async {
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
        XCTAssertEqual(own.pushes.flatMap(\.entries).map(\.name), ["a.example"])
        XCTAssertEqual(admin.pushes.flatMap(\.entries).map(\.name), ["b.example"], "others stay hidden while the setting says so")
        XCTAssertTrue(metricsOnly.pushes.isEmpty)
        h.setOthersHiddenProvider { false }
        await h.ingest([(record("c.example"), DNSProcessInfo(path: "/x", userID: 501))])
        XCTAssertEqual(admin.pushes.flatMap(\.entries).map(\.name), ["b.example", "c.example"])
        let last = own.pushes.last!
        XCTAssertEqual(last.previousLogSequence, 2)
        XCTAssertEqual(last.lastLogSequence, 3)
        XCTAssertEqual(own.pushes.map(\.sequence), own.pushes.map(\.sequence).sorted())
        // a metrics report goes to metric subscribers, whole and aggregate only
        let report = DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: t0, queryCount: 3))
        let ack = await h.ingestMetrics(report)
        XCTAssertTrue(ack.loggingActive)
        XCTAssertEqual(metricsOnly.pushes.last?.metrics?.report?.summaryMetrics.queryCount, 3)
        XCTAssertTrue(metricsOnly.pushes.last?.entries.isEmpty ?? false)
        XCTAssertNotNil(own.pushes.last?.metrics)
        h.unsubscribe(a)
        let before = own.pushes.count
        await h.ingest([(record("d.example"), DNSProcessInfo(path: "/x", userID: 501))])
        XCTAssertEqual(own.pushes.count, before)
        XCTAssertEqual(h.subscriberCount, 2)
    }

    func testLoggingIsOnDemandAndMetricsGoStale() async {
        let clock = MutableClock(t0)
        let h = hub(clock: clock)
        XCTAssertFalse(h.loggingActive)
        var snapshot = h.metricsSnapshot()
        XCTAssertNil(snapshot.report)
        XCTAssertTrue(snapshot.stale)
        let ack0 = await h.ingestMetrics(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: t0)))
        XCTAssertFalse(ack0.loggingActive, "nobody is watching")
        snapshot = h.metricsSnapshot()
        XCTAssertFalse(snapshot.stale)
        XCTAssertEqual(snapshot.receivedAt, t0)
        clock.advance(31)
        XCTAssertTrue(h.metricsSnapshot().stale)
        // a log query keeps production on for two minutes
        _ = try! h.query(DNSLogFilter(), limit: 1, viewer: me, includeOthers: false)
        XCTAssertTrue(h.loggingActive)
        clock.advance(119)
        XCTAssertTrue(h.loggingActive)
        clock.advance(2)
        XCTAssertFalse(h.loggingActive)
        // a log subscriber keeps it on for as long as it is connected
        let id = h.subscribe(principal: AgentPrincipal(userID: me, sessionID: "s"), interest: DNSSubscription(), othersAllowed: false) { _ in }
        clock.advance(1_000)
        XCTAssertTrue(h.loggingActive)
        let ack1 = await h.ingest(mine([record("x.example")]))
        XCTAssertTrue(ack1.loggingActive)
        h.unsubscribe(id)
        XCTAssertFalse(h.loggingActive)
        // metrics-only subscribers do not turn logging on
        _ = h.subscribe(principal: AgentPrincipal(userID: me, sessionID: "s"), interest: DNSSubscription(metrics: true, log: false), othersAllowed: false) {
            _ in
        }
        XCTAssertFalse(h.loggingActive)
    }

    func testWireTypesRoundTrip() throws {
        let report = DNSMetricsReport(
            summaryMetrics: DNSSummaryMetrics(creationDate: t0, queryCount: 5, queriesByProtocol: ["tls": 4, "udp": 1]),
            primaryResolverMetrics: DNSResolverMetrics(
                creationDate: t0, endpoint: "9.9.9.9:853", dnsProtocol: .tls, completionCount: 4, successCount: 4, averageResponseTime: 0.03),
            secondaryResolverMetrics: nil, exceptionResolverMetrics: DNSResolverMetrics(creationDate: t0, dnsProtocol: .udp))
        let data = try WireCoding.encoder.encode(report)
        XCTAssertEqual(try WireCoding.decoder.decode(DNSMetricsReport.self, from: data), report)
        let text = String(decoding: data, as: UTF8.self)
        for key in [
            "summaryMetrics", "primaryResolverMetrics", "exceptionResolverMetrics", "completionCount", "successCount", "averageResponseTime", "dnsProtocol"
        ] { XCTAssertTrue(text.contains(key), key) }
        XCTAssertFalse(text.contains("secondaryResolverMetrics"), "absent cards are omitted")
        for outcome in DNSLogOutcome.allCases { XCTAssertEqual(try JSONDecoder().decode(DNSLogOutcome.self, from: try JSONEncoder().encode(outcome)), outcome) }
        XCTAssertEqual(DNSLogOutcome.allCases.filter(\.isError).count, DNSLogOutcome.allCases.count - 3, "answered, truncated and blocked are not errors")
    }

    // MARK: real XPC

    func testProviderToAgentOverRealXPCWithPushAndQueries() async throws {
        let processes = FakeProcesses()
        let dns = DNSTelemetryHub(capacity: 50)
        let h = try await ServiceHarness.make(dns: dns, processResolver: processes)
        defer { Task { await h.shutdown() } }
        let other: UInt32 = me &+ 1
        let otherToken = Data(repeating: 9, count: AuditProcessIdentity.auditTokenByteCount)
        processes.set(h.token, DNSProcessInfo(path: h.executablePath, userID: me))
        processes.set(otherToken, DNSProcessInfo(path: "/usr/bin/other", userID: other))
        let recorder = PushRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let provider = h.connectProvider()

        // subscribe first: the reply holds the starting point
        let reply = try await h.agentDecode(DNSSubscriptionReply.self, agent) { proxy, done in
            proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription())) ?? Data(), withReply: done)
        }
        XCTAssertEqual(reply.lastLogSequence, 0)
        XCTAssertEqual(reply.capacity, 50)
        XCTAssertNil(reply.metrics.report)

        // the proxy reports metrics and entries over the provider role
        let report = DNSMetricsReport(
            summaryMetrics: DNSSummaryMetrics(creationDate: Date(), queryCount: 7, answeredCount: 6, failureCount: 1),
            primaryResolverMetrics: DNSResolverMetrics(creationDate: Date(), endpoint: "9.9.9.9:853", dnsProtocol: .tls, completionCount: 6, successCount: 6))
        let metricsAck = try await h.providerCall(provider) {
            $0.sendDNSMetrics(payload: (try? WireCoding.encoder.encode(report)) ?? Data(), withReply: $1)
        }
        XCTAssertTrue(try WireCoding.decoder.decode(DNSTelemetryAck.self, from: metricsAck).loggingActive, "a subscriber is watching")
        var mine = record("mine.example")
        mine.appAuditToken = h.token
        var theirs = record("theirs.example", .timeout)
        theirs.appAuditToken = otherToken
        var anonymous = record("anon.example")
        anonymous.appAuditToken = nil
        let batch = DNSLogBatch(entries: [mine, theirs, anonymous])
        let logAck = try await h.providerCall(provider) {
            $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(batch)) ?? Data(), withReply: $1)
        }
        XCTAssertEqual(try WireCoding.decoder.decode(DNSTelemetryAck.self, from: logAck).accepted, 3)

        // metrics query
        let snapshot = try await h.agentDecode(DNSMetricsSnapshot.self, agent) { proxy, done in proxy.dnsMetrics?(withReply: done) }
        XCTAssertEqual(snapshot.report?.summaryMetrics.queryCount, 7)
        XCTAssertEqual(snapshot.report?.primaryResolverMetrics?.dnsProtocol, .tls)
        XCTAssertFalse(snapshot.stale)

        // log query: own entry only, with the service's facts attached
        let result = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(DNSLogFilter())) ?? Data(), limit: 100, withReply: done)
        }
        XCTAssertEqual(result.entries.map(\.name), ["mine.example"])
        XCTAssertEqual(result.entries.first?.process, h.executablePath)
        XCTAssertEqual(result.entries.first?.userID, me)
        XCTAssertEqual(result.lastSequence, 3)

        // the push carried the same visible entry and the metrics
        let pushed = await recorder.waitFor { recorder in recorder.entries.count == 1 && recorder.pushes.contains { $0.metrics?.report != nil } }
        XCTAssertTrue(pushed)
        XCTAssertEqual(recorder.entries.map(\.name), ["mine.example"])
        XCTAssertEqual(recorder.pushes.first { !$0.entries.isEmpty }?.lastLogSequence, 3)

        // others: refused by default even when asked; allowed once the setting is off and the caller is an administrator
        var filter = DNSLogFilter()
        filter.includeOtherUsers = true
        let asked = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(filter)) ?? Data(), limit: 100, withReply: done)
        }
        XCTAssertEqual(asked.entries.map(\.name), ["mine.example"])
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current.revision,
                data: Data(#"{"schema":1,"settings":{"security":{"hideConnectionsFromOtherUsers":false},"monitor":{},"profiles":{}}}"#.utf8)))
        let everyone = try await h.agentDecode(DNSLogResult.self, agent) { proxy, done in
            proxy.dnsLog?(payload: (try? WireCoding.encoder.encode(filter)) ?? Data(), limit: 100, withReply: done)
        }
        XCTAssertEqual(everyone.entries.map(\.name), ["mine.example", "theirs.example", "anon.example"])

        // bad requests
        do {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsLog?(payload: Data("{".utf8), limit: 10, withReply: done) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Malformed request")) }
        do {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsLog?(payload: Data("{}".utf8), limit: 0, withReply: done) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Limit must be 1...1000")) }
        do {
            _ = try await h.providerCall(provider) { $0.sendDNSLogEntries(payload: Data("nope".utf8), withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Malformed log entries")) }
        let tooMany = DNSLogBatch(entries: Array(repeating: mine, count: DNSLogBatch.maximumEntries + 1))
        do {
            _ = try await h.providerCall(provider) { $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(tooMany)) ?? Data(), withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Too many entries")) }

        // unsubscribing stops pushes
        let off = try await h.agentCall(agent) { proxy, done in proxy.unsubscribeFromDNS?(withReply: { done(Data([$0 ? 1 : 0]), nil) }) }
        XCTAssertEqual(off, Data([1]))
        let seen = recorder.pushes.count
        _ = try await h.providerCall(provider) {
            $0.sendDNSLogEntries(payload: (try? WireCoding.encoder.encode(DNSLogBatch(entries: [mine]))) ?? Data(), withReply: $1)
        }
        // The ingest that would have pushed has finished; a round trip on the agent connection lets any push it sent arrive first.
        try await h.barrier(agent)
        XCTAssertEqual(recorder.pushes.count, seen)
        await h.shutdown()
    }

    func testWithoutAHubTheCallsAnswerUnavailableAndTheSubscriptionIsDroppedWithTheConnection() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        do {
            _ = try await h.agentCall(agent) { proxy, done in proxy.dnsMetrics?(withReply: done) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .unavailable) }
        do {
            _ = try await h.providerCall(provider) { $0.sendDNSMetrics(payload: Data("{}".utf8), withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertTrue(error == .unavailable || error == .invalid("Malformed metrics")) }
        await h.shutdown()

        let dns = DNSTelemetryHub()
        let withHub = try await ServiceHarness.make(dns: dns)
        let connection = withHub.connectAgent(receiver: PushRecorder())
        _ = try await withHub.agentCall(connection) { proxy, done in
            proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription())) ?? Data(), withReply: done)
        }
        XCTAssertEqual(dns.subscriberCount, 1)
        // an empty interest is refused
        do {
            _ = try await withHub.agentCall(connection) { proxy, done in
                proxy.subscribeToDNS?(payload: (try? WireCoding.encoder.encode(DNSSubscription(metrics: false, log: false))) ?? Data(), withReply: done)
            }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Nothing to subscribe to")) }
        connection.invalidate()
        let dropped = await waitForTeardown { dns.subscriberCount == 0 }
        XCTAssertTrue(dropped)
        await withHub.shutdown()
    }
}

private extension DNSTelemetryHub {
    var lastSequenceAfterClear: UInt64 { lastLogSequence }
}
