import XCTest
import Clocks
import Foundation
import PolicyCore
import PortsTestSupport
import PolicyService
import ProcessIdentityBoundary
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

/// Scripted answers for the gate: name -> result, with an optional delay and a count of what was asked.
private final class FakeBlockChecker: DNSBlockChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: DNSBlockCheckResult] = [:]
    private var asked: [DNSBlockQuery] = []
    private var answered = 0
    var delay: TimeInterval = 0
    var fallback: DNSBlockCheckResult = .allowed
    private let clock: any WallClock
    init(clock: any WallClock) { self.clock = clock }
    func set(_ name: String, _ result: DNSBlockCheckResult) { lock.withLock { table[name] = result } }
    var queries: [DNSBlockQuery] { lock.withLock { asked } }
    /// How many `check` calls have returned.
    var completed: Int { lock.withLock { answered } }
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult] {
        lock.withLock { asked += queries }
        if delay > 0 { try? await clock.sleep(for: delay) }
        defer { lock.withLock { answered += 1 } }
        return queries.map { query in lock.withLock { table[query.name.lowercased()] } ?? fallback }
    }
}
private final class EventLog: DNSTelemetryRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DNSQueryEvent] = []
    func queryBegan() {}
    func queryEnded(_ event: DNSQueryEvent) { lock.withLock { items.append(event) } }
    var events: [DNSQueryEvent] { lock.withLock { items } }
}

final class DNSBlockingTests: XCTestCase {
    private let token = Data(repeating: 7, count: 32)
    private let blocked = DNSBlockCheckResult.blocked(DNSBlockVerdict(ruleID: "rule-1", groupID: "list-1"))

    private func rig(
        timeout: TimeInterval = 1, lifetime: TimeInterval = 30, retryAfterFailure: TimeInterval = 1, clock: ManualClock = ManualClock(), log: EventLog? = nil,
        setup: (FakeBlockChecker) -> Void = { _ in }
    ) -> (handler: DNSQueryHandler, checker: FakeBlockChecker, upstream: ScriptedUpstream, sink: RecordingSink, gate: DNSBlockGate) {
        let checker = FakeBlockChecker(clock: clock)
        setup(checker)
        let gate = DNSBlockGate(checker: checker, timeout: timeout, cacheLifetime: lifetime, retryAfterFailure: retryAfterFailure, clock: clock)
        let upstream = ScriptedUpstream.answering()
        let sink = RecordingSink()
        return (DNSQueryHandler(upstream: upstream, sink: sink, telemetry: log, blocker: gate, clock: clock), checker, upstream, sink, gate)
    }

    // MARK: local answers

    func testBlockedAIsAnsweredWithZeroAddressAndNeverReachesAResolver() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        let query = DNS.query("TrAcKeR.example", id: 0xBEEF)
        let reply = try await XCTUnwrapAsync(await r.handler.handle(query, channel: .datagram, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        XCTAssertEqual(DNS.id(reply), 0xBEEF)
        XCTAssertTrue(message.isResponse)
        XCTAssertEqual(message.responseCode, 0)
        XCTAssertEqual(DNS.flags(reply) & 0x0100, 0x0100, "RD echoed")
        XCTAssertEqual(DNS.flags(reply) & 0x0080, 0x0080, "RA set")
        XCTAssertEqual(DNS.flags(reply) & 0x0400, 0, "not authoritative")
        XCTAssertEqual(message.questions.count, 1)
        XCTAssertEqual(DNSReplyBuilder.questionBytes(in: reply), DNSReplyBuilder.questionBytes(in: query), "question echoed byte for byte (0x20 case)")
        XCTAssertEqual(message.answers.count, 1)
        let answer = message.answers[0]
        XCTAssertEqual(answer.type, 1)
        XCTAssertEqual(answer.recordClass, 1)
        XCTAssertEqual(answer.ttl, 60)
        guard case .address(let address) = answer.value else { return XCTFail("expected an address") }
        XCTAssertEqual(address, "0.0.0.0")
        XCTAssertTrue(r.upstream.received.isEmpty, "nothing is sent to a resolver")
        XCTAssertTrue(r.sink.observations.isEmpty, "a blocked name is never attributed to later connections")
        XCTAssertEqual(r.handler.statistics.snapshot.blocked, 1)
        XCTAssertEqual(r.handler.statistics.snapshot.answered, 0)
    }

    func testBlockedAAAAIsAnsweredWithTheUnspecifiedAddress() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        let reply = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("tracker.example", type: 28), channel: .stream, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        XCTAssertEqual(message.responseCode, 0)
        XCTAssertEqual(message.answers.count, 1)
        XCTAssertEqual(message.answers[0].type, 28)
        XCTAssertEqual(message.answers[0].ttl, 60)
        guard case .address(let address) = message.answers[0].value else { return XCTFail("expected an address") }
        XCTAssertTrue(address == "::" || address == "0:0:0:0:0:0:0:0", address)
        XCTAssertTrue(r.upstream.received.isEmpty)
    }

    func testOtherTypesGetNoErrorWithoutAnswers() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        for type: UInt16 in [65, 64, 5, 16, 15, 255, 99] {
            let query = DNS.query("tracker.example", type: type, id: 0x1000 + type)
            let reply = try await XCTUnwrapAsync(await r.handler.handle(query, channel: .datagram, appAuditToken: token))
            let message = try DNSWireParser.parse(reply)
            XCTAssertEqual(message.responseCode, 0, "type \(type): NOERROR, never NXDOMAIN or SERVFAIL")
            XCTAssertEqual(message.answers.count, 0, "type \(type): NODATA")
            XCTAssertEqual(message.questions.count, 1)
            XCTAssertEqual(message.questions[0].type, type)
            XCTAssertEqual(DNS.id(reply), 0x1000 + type)
        }
        XCTAssertTrue(r.upstream.received.isEmpty)
        XCTAssertEqual(r.handler.statistics.snapshot.blocked, 7)
    }

    func testEDNSQueryGetsAnOPTRecordInTheLocalAnswer() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        let reply = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("tracker.example", edns: 4096), channel: .datagram, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        XCTAssertEqual(message.additionals.count, 1)
        XCTAssertEqual(message.additionals[0].type, 41)
        XCTAssertEqual(message.answers.count, 1)
    }

    func testAllowedNamesAndQueriesWithoutATokenAreForwardedNormally() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        let ok = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token))
        XCTAssertEqual(try DNSWireParser.parse(ok).answers.count, 1)
        XCTAssertEqual(r.upstream.received.count, 1)
        // Without an audit token the service cannot resolve the process, so the proxy does not ask and does not block.
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: nil)
        XCTAssertEqual(r.upstream.received.count, 2)
        XCTAssertEqual(r.checker.queries.map(\.name), ["fine.example"])
        XCTAssertEqual(r.handler.statistics.snapshot.blocked, 0)
    }

    func testOnlyInternetClassQueriesAreChecked() async throws {
        let r = rig { $0.set("tracker.example", self.blocked) }
        var query = Array(DNS.query("tracker.example"))
        query[query.count - 1] = 3  // class CHAOS
        _ = await r.handler.handle(Data(query), channel: .datagram, appAuditToken: token)
        XCTAssertTrue(r.checker.queries.isEmpty)
        XCTAssertEqual(r.upstream.received.count, 1)
    }

    func testBlockedReplyBuilderRefusesWhatItCannotEcho() {
        XCTAssertNil(DNSReplyBuilder.blockedReply(to: Data(), type: 1))
        XCTAssertNil(DNSReplyBuilder.blockedReply(to: Data(repeating: 0, count: 12), type: 1), "no question")
        var truncated = Array(DNS.query("tracker.example"))
        truncated.removeLast(6)
        XCTAssertNil(DNSReplyBuilder.blockedReply(to: Data(truncated), type: 1))
        XCTAssertNotNil(DNSReplyBuilder.blockedReply(to: DNS.query("tracker.example"), type: 1))
    }

    // MARK: cache

    func testAnswersAreCachedPerApplicationAndNameForTheLifetime() async throws {
        let clock = ManualClock()
        let r = rig(lifetime: 30, clock: clock) { $0.set("tracker.example", self.blocked) }
        let other = Data(repeating: 8, count: 32)
        for _ in 0..<3 { _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token) }
        _ = await r.handler.handle(DNS.query("TRACKER.example", type: 28), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(r.checker.queries.count, 1, "repeats and other types of the same name cost no round trip, whatever the case")
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: other)
        XCTAssertEqual(r.checker.queries.count, 2, "another application is asked separately")
        // Allowed answers are cached too.
        for _ in 0..<3 { _ = await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token) }
        XCTAssertEqual(r.checker.queries.count, 3)
        clock.advance(by: 29)
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(r.checker.queries.count, 3, "still cached after 29 s")
        clock.advance(by: 2)
        r.checker.set("tracker.example", .allowed)
        let reply = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        XCTAssertEqual(r.checker.queries.count, 4, "asked again after the lifetime")
        XCTAssertEqual(r.upstream.received.count, 4, "three fine.example lookups and now the unblocked name: the policy change shows")
        XCTAssertEqual(try DNSWireParser.parse(reply).answers.count, 1)
    }

    func testConcurrentLookupsOfOneNameShareOneRequest() async throws {
        let clock = ManualClock()
        let r = rig(clock: clock) {
            $0.set("tracker.example", self.blocked)
            $0.delay = 0.1
        }
        let a = Task { await r.handler.handle(DNS.query("tracker.example", type: 1), channel: .datagram, appAuditToken: self.token) }
        let aaaa = Task { await r.handler.handle(DNS.query("tracker.example", type: 28), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(3)  // the shared request's delay and each lookup's deadline
        clock.advance(by: 0.1)
        let replies = await [a.value, aaaa.value]
        XCTAssertEqual(replies.compactMap { $0 }.count, 2)
        XCTAssertEqual(r.checker.queries.count, 1)
        XCTAssertEqual(r.gate.requestCount, 1)
        XCTAssertTrue(r.upstream.received.isEmpty)
    }

    func testCacheIsBounded() async {
        let checker = FakeBlockChecker(clock: SystemClock())
        let gate = DNSBlockGate(checker: checker, cacheLimit: 8)
        for index in 0..<40 { _ = await gate.verdict(name: "n\(index).example", queryType: 1, token: token) }
        _ = await gate.verdict(name: "n39.example", queryType: 1, token: token)
        XCTAssertEqual(checker.queries.count, 40, "the newest entry is still cached")
    }

    // MARK: fail open

    func testSlowServiceFailsOpenWithinTheDeadlineAndIsNotCached() async throws {
        let clock = ManualClock()
        let r = rig(timeout: 0.05, retryAfterFailure: 1, clock: clock) {
            $0.set("tracker.example", self.blocked)
            $0.delay = 0.4
        }
        let first = Task { await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(2)  // the slow service and the gate's deadline
        clock.advance(by: 0.05)
        let firstReply = await first.value
        let reply = try XCTUnwrap(firstReply)
        XCTAssertEqual(clock.sleeperCount, 1, "the query did not wait for the slow service")
        XCTAssertEqual(r.upstream.received.count, 1, "forwarded normally")
        XCTAssertEqual(try DNSWireParser.parse(reply).answers.count, 1)
        XCTAssertEqual(r.handler.statistics.snapshot.blocked, 0)
        // While suspended the service is not asked at all, so a dead service costs one deadline, not one per query.
        _ = await r.handler.handle(DNS.query("other.example"), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(r.checker.queries.count, 1)
        // The late answer fills the cache once the suspension is over, so the next query is blocked without a new request.
        clock.advance(by: 0.4)
        await until("the slow service answered") { r.checker.completed == 1 }
        clock.advance(by: 2)
        let next = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        XCTAssertEqual(try DNSWireParser.parse(next).answers.first.map { $0.ttl }, 60)
        XCTAssertEqual(r.upstream.received.count, 2, "only the first and the unrelated name were forwarded")
    }

    func testUnavailableServiceMeansResolveNormallyAndAskAgainLater() async throws {
        let clock = ManualClock()
        let r = rig(retryAfterFailure: 1, clock: clock) { $0.fallback = .unavailable }
        for _ in 0..<2 { _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token) }
        XCTAssertEqual(r.upstream.received.count, 2)
        XCTAssertEqual(r.checker.queries.count, 1, "suspended after the failure")
        clock.advance(by: 1.5)
        r.checker.fallback = .blocked(DNSBlockVerdict(ruleID: "r", groupID: nil))
        let reply = try await XCTUnwrapAsync(await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token))
        XCTAssertEqual(r.checker.queries.count, 2)
        XCTAssertEqual(r.upstream.received.count, 2, "blocked once the service answers again")
        XCTAssertEqual(try DNSWireParser.parse(reply).answers.count, 1)
    }

    // MARK: telemetry

    func testBlockedQueryIsLoggedWithTheRuleAndCountedApartFromAnswers() async throws {
        let log = EventLog()
        let r = rig(log: log) { $0.set("tracker.example", self.blocked) }
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token)
        _ = await r.handler.handle(DNS.query("tracker.example", type: 65), channel: .stream, appAuditToken: token)
        _ = await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token)
        let events = log.events
        XCTAssertEqual(events.map(\.outcome), [.blocked, .blocked, .answered])
        XCTAssertEqual(events[0].ruleID, "rule-1")
        XCTAssertEqual(events[0].groupID, "list-1")
        XCTAssertEqual(events[0].responseCode, 0)
        XCTAssertEqual(events[0].answerSummary, "A 0.0.0.0")
        XCTAssertEqual(events[0].message, "blocked by rule rule-1")
        XCTAssertEqual(events[0].queryType, "A")
        XCTAssertEqual(events[1].queryType, "HTTPS")
        XCTAssertNil(events[1].answerSummary)
        XCTAssertNil(events[0].endpoint)
        XCTAssertNil(events[0].route)
        XCTAssertNil(events[2].ruleID)

        let collector = DNSTelemetryCollector()
        collector.setLoggingActive(true)
        for event in events {
            collector.queryBegan()
            collector.queryEnded(event)
        }
        let summary = collector.report().summaryMetrics
        XCTAssertEqual(summary.queryCount, 3)
        XCTAssertEqual(summary.blockedCount, 2)
        XCTAssertEqual(summary.answeredCount, 1)
        XCTAssertEqual(summary.failureCount, 0)
        XCTAssertEqual(DNSTelemetryCollector.role(of: events[0]), DNSResolverRole.none, "a blocked query belongs to no resolver card")
        let records = collector.takeLogRecords()
        XCTAssertEqual(records.map(\.outcome), [.blocked, .blocked, .answered])
        XCTAssertEqual(records[0].ruleID, "rule-1")
        XCTAssertEqual(records[0].groupID, "list-1")
        XCTAssertNil(records[2].ruleID)
        XCTAssertEqual(records[0].resolverRole, DNSResolverRole.none)
        XCTAssertNil(records[0].resolver)
        XCTAssertEqual(collector.report().primaryResolverMetrics?.completionCount ?? 0, 1, "only the forwarded query is a resolver completion")
    }

    func testSummaryReportsZeroBlockedWhenNothingWasBlocked() {
        let collector = DNSTelemetryCollector()
        XCTAssertEqual(collector.report().summaryMetrics.blockedCount, 0)
    }

    // MARK: real XPC boundary

    func testGateAsksTheRealServiceOverTheCodePinnedChannel() async throws {
        let myToken = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(myToken)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        var group = RuleGroup(id: "ads", isBlocklist: true)
        group.name = "Ads"
        var rule = Rule(id: "r-ads", action: .deny, destination: Destination(.domain, "ads.example"))
        rule.groupID = "ads"
        var allow = Rule(id: "r-ok", action: .allow, destination: Destination(.host, "ok.ads.example"))
        allow.process = IdentityPattern(path: "/nonexistent")
        var scoped = Rule(id: "r-scoped", action: .deny, destination: Destination(.host, "me.example"))
        // the filter's own attribution (may be the responsible app)
        let resolver = TrustedDNSQueryIdentityResolver(resolver: .live, clock: SystemClock())
        scoped.process = IdentityPattern(path: try XCTUnwrap(resolver.identity(forAuditToken: myToken)).process.path)
        var elsewhere = Rule(id: "r-elsewhere", action: .deny, destination: Destination(.host, "else.example"))
        elsewhere.process = IdentityPattern(path: "/usr/bin/curl")
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [rule, allow, scoped, elsewhere], groups: [group]))
        let enabled = LockedFlag(true)
        let listener = AuthenticatedProviderListener(
            listener: .anonymous(), pin: pin, coordinator: coordinator, dns: nil, dnsBlockingEnabled: { enabled.value })
        listener.activate()
        defer { listener.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: listener.listener.endpoint, daemonPin: pin, requestTimeout: 2)
        defer { sink.invalidate() }

        let results = await sink.check([
            DNSBlockQuery(name: "x.ads.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "ok.ads.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "me.example", queryType: 28, appAuditToken: myToken), DNSBlockQuery(name: "else.example", queryType: 1, appAuditToken: myToken),
            DNSBlockQuery(name: "fine.example", queryType: 1, appAuditToken: myToken)
        ])
        // ok.ads.example has an allow rule (for another process, which still counts): the filter decides per connection. else.example is
        // denied for curl only, and this process is not curl.
        XCTAssertEqual(
            results,
            [
                .blocked(DNSBlockVerdict(ruleID: "r-ads", groupID: "ads")), .allowed,
                .blocked(DNSBlockVerdict(ruleID: "r-scoped", groupID: nil)), .allowed, .allowed
            ])
        // Setting off: the service answers "not blocked" for everything.
        enabled.value = false
        let off = await sink.check([DNSBlockQuery(name: "x.ads.example", queryType: 1, appAuditToken: myToken)])
        XCTAssertEqual(off, [.allowed])
        // Too many or no queries never reach the wire.
        let none = await sink.check([])
        XCTAssertTrue(none.isEmpty)
        // End to end through the gate and handler.
        enabled.value = true
        let handler = DNSQueryHandler(upstream: ScriptedUpstream.answering(), blocker: DNSBlockGate(checker: sink, timeout: 2))
        let reply = try await XCTUnwrapAsync(await handler.handle(DNS.query("x.ads.example"), channel: .datagram, appAuditToken: myToken))
        XCTAssertEqual(try DNSWireParser.parse(reply).answers.first?.ttl, 60)
        XCTAssertEqual(handler.statistics.snapshot.blocked, 1)
    }

    func testUnreachableServiceFailsOpenThroughTheRealSink() async throws {
        let myToken = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(try AuditProcessIdentity.resolveTrustedAuditToken(myToken).codeDirectoryHash))
        let listener = NSXPCListener.anonymous()  // nobody listens: the connection never becomes ready
        let sink = XPCDNSObservationSink(endpoint: listener.endpoint, daemonPin: pin, requestTimeout: 0.1)
        defer { sink.invalidate() }
        let results = await sink.check([DNSBlockQuery(name: "x.example", queryType: 1, appAuditToken: myToken)])
        XCTAssertEqual(results, [.unavailable])
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool
    init(_ value: Bool) { flag = value }
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}
