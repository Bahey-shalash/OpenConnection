import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// A blocked name is answered by the proxy itself and never reaches a resolver (N01, N07): the local answers by query type, which
/// queries are checked at all, and the telemetry of a blocked query. The gate's cache and fail-open rules are in `DNSBlockGateTests`.
extension DNSQueryHandlerTests {
    // MARK: local answers

    var blocked: DNSBlockCheckResult { .blocked(DNSBlockVerdict(ruleID: "rule-1", groupID: "list-1")) }

    @Test("a blocked A query is answered with the zero address and never reaches a resolver")
    func blockedAIsAnsweredWithZeroAddressAndNeverReachesAResolver() async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        let query = DNS.query("TrAcKeR.example", id: 0xBEEF)
        let reply = try #require(await r.handler.handle(query, channel: .datagram, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        #expect(DNS.id(reply) == 0xBEEF)
        #expect(message.isResponse)
        #expect(message.responseCode == 0)
        #expect(DNS.flags(reply) & 0x0100 == 0x0100, "RD echoed")
        #expect(DNS.flags(reply) & 0x0080 == 0x0080, "RA set")
        #expect(DNS.flags(reply) & 0x0400 == 0, "not authoritative")
        #expect(message.questions.count == 1)
        #expect(DNSReplyBuilder.questionBytes(in: reply) == DNSReplyBuilder.questionBytes(in: query), "question echoed byte for byte (0x20 case)")
        #expect(message.answers.count == 1)
        let answer = message.answers[0]
        #expect(answer.type == 1)
        #expect(answer.recordClass == 1)
        #expect(answer.ttl == 60)
        guard case .address(let address) = answer.value else {
            Issue.record("expected an address")
            return
        }
        #expect(address == "0.0.0.0")
        #expect(r.upstream.received.isEmpty, "nothing is sent to a resolver")
        #expect(r.sink.observations.isEmpty, "a blocked name is never attributed to later connections")
        #expect(r.handler.statistics.snapshot.blocked == 1)
        #expect(r.handler.statistics.snapshot.answered == 0)
    }

    @Test("a blocked AAAA query is answered with the unspecified address")
    func blockedAAAAIsAnsweredWithTheUnspecifiedAddress() async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        let reply = try #require(await r.handler.handle(DNS.query("tracker.example", type: 28), channel: .stream, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        #expect(message.responseCode == 0)
        #expect(message.answers.count == 1)
        #expect(message.answers[0].type == 28)
        #expect(message.answers[0].ttl == 60)
        guard case .address(let address) = message.answers[0].value else {
            Issue.record("expected an address")
            return
        }
        #expect(address == "::" || address == "0:0:0:0:0:0:0:0", "\(address)")
        #expect(r.upstream.received.isEmpty)
    }

    @Test("a blocked name of another type gets NOERROR with no answers", arguments: [65, 64, 5, 16, 15, 255, 99] as [UInt16])
    func otherTypesGetNoErrorWithoutAnswers(type: UInt16) async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        let query = DNS.query("tracker.example", type: type, id: 0x1000 + type)
        let reply = try #require(await r.handler.handle(query, channel: .datagram, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        #expect(message.responseCode == 0, "type \(type): NOERROR, never NXDOMAIN or SERVFAIL")
        #expect(message.answers.count == 0, "type \(type): NODATA")
        #expect(message.questions.count == 1)
        #expect(message.questions[0].type == type)
        #expect(DNS.id(reply) == 0x1000 + type)
        #expect(r.upstream.received.isEmpty)
        #expect(r.handler.statistics.snapshot.blocked == 1)
    }

    @Test(
        "a question about other DNS servers is answered empty and never forwarded",
        arguments: ["_dns.resolver.arpa", "_DNS.Resolver.ARPA", "use-application-dns.net"], [1, 28, 64] as [UInt16])
    func questionsAboutOtherServersStayHere(name: String, type: UInt16) async throws {
        let r = blockingRig { _ in }
        let reply = try #require(await r.handler.handle(DNS.query(name, type: type), channel: .datagram, appAuditToken: nil))
        let message = try DNSWireParser.parse(reply)
        #expect(message.responseCode == 0)
        #expect(message.answers.isEmpty)
        #expect(message.questions.count == 1)
        #expect(r.upstream.received.isEmpty, "the answer would let macOS or the browser ask that server directly")
        #expect(r.handler.statistics.snapshot.answered == 1)
        #expect(r.handler.statistics.snapshot.blocked == 0)
    }

    @Test("an onion name does not exist and is never forwarded", arguments: ["onion", "abc.onion", "www.ABC.Onion"], [1, 28, 65] as [UInt16])
    func onionNamesStayHere(name: String, type: UInt16) async throws {
        let r = blockingRig { _ in }
        let reply = try #require(await r.handler.handle(DNS.query(name, type: type), channel: .datagram, appAuditToken: nil))
        #expect(DNS.rcode(reply) == 3)
        #expect(r.upstream.received.isEmpty)
        #expect(r.handler.statistics.snapshot.answered == 1)
    }

    @Test(
        "a name that only looks like one of these is forwarded",
        arguments: ["myresolver.arpa", "www.use-application-dns.net", "resolver.arpa.example", "myonion", "onion.example"])
    func similarNamesAreForwarded(name: String) async throws {
        let r = blockingRig { _ in }
        _ = await r.handler.handle(DNS.query(name), channel: .datagram, appAuditToken: token)
        #expect(r.upstream.received.count == 1)
    }

    @Test("an EDNS query gets an OPT record in the local answer")
    func ednsQueryGetsAnOPTRecordInTheLocalAnswer() async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        let reply = try #require(await r.handler.handle(DNS.query("tracker.example", edns: 4096), channel: .datagram, appAuditToken: token))
        let message = try DNSWireParser.parse(reply)
        #expect(message.additionals.count == 1)
        #expect(message.additionals[0].type == 41)
        #expect(message.answers.count == 1)
    }

    @Test("allowed names and queries without a token are forwarded normally")
    func allowedNamesAndQueriesWithoutATokenAreForwardedNormally() async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        let ok = try #require(await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token))
        #expect(try DNSWireParser.parse(ok).answers.count == 1)
        #expect(r.upstream.received.count == 1)
        // Without an audit token the service cannot resolve the process, so the proxy does not ask and does not block.
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: nil)
        #expect(r.upstream.received.count == 2)
        #expect(r.checker.queries.map(\.name) == ["fine.example"])
        #expect(r.handler.statistics.snapshot.blocked == 0)
    }

    @Test("only Internet-class queries are checked")
    func onlyInternetClassQueriesAreChecked() async throws {
        let r = blockingRig { $0.set("tracker.example", self.blocked) }
        var query = Array(DNS.query("tracker.example"))
        query[query.count - 1] = 3  // class CHAOS
        _ = await r.handler.handle(Data(query), channel: .datagram, appAuditToken: token)
        #expect(r.checker.queries.isEmpty)
        #expect(r.upstream.received.count == 1)
    }

    // MARK: names behind an alias

    private func aliasRig(_ setup: (FakeBlockChecker) -> Void) -> (handler: DNSQueryHandler, checker: FakeBlockChecker, sink: RecordingSink, log: EventLog) {
        let clock = ManualClock()
        let checker = FakeBlockChecker(clock: clock)
        setup(checker)
        let sink = RecordingSink()
        let log = EventLog()
        let upstream = ScriptedUpstream { query in
            DNS.response(
                to: query,
                answers: [
                    DNS.cname("metrics.shop.example", "shop.Tracker.example"), DNS.cname("shop.tracker.example", "edge.example"),
                    DNS.a("edge.example", 1)
                ])
        }
        let gate = DNSBlockGate(checker: checker, clock: clock)
        return (DNSQueryHandler(upstream: upstream, sink: sink, telemetry: log, blocker: gate, clock: clock), checker, sink, log)
    }

    @Test("a name that points to a blocked one gets the proxy's answer instead of the address")
    func aNameThatPointsToABlockedOneIsBlocked() async throws {
        let r = aliasRig {
            $0.set("shop.tracker.example", .blocked(DNSBlockVerdict(ruleID: "rule-1", groupID: "list-1", alias: "shop.tracker.example")))
        }
        let query = DNS.query("metrics.shop.example")
        let message = try DNSWireParser.parse(try #require(await r.handler.handle(query, channel: .datagram, appAuditToken: token)))
        #expect(message.answers.count == 1)
        guard case .address("0.0.0.0")? = message.answers.first?.value else {
            Issue.record("expected the zero address")
            return
        }
        #expect(r.sink.observations.isEmpty, "the address behind it is not attributed to the name")
        #expect(r.handler.statistics.snapshot.blocked == 1 && r.handler.statistics.snapshot.answered == 0)
        #expect(r.log.events.map(\.outcome) == [.blocked])
        #expect(r.log.events.first?.ruleID == "rule-1")
        #expect(r.log.events.first?.message == "blocked by rule rule-1, because it points to shop.tracker.example")
        #expect(r.checker.queries.map(\.aliases) == [nil, ["shop.tracker.example", "edge.example"]])
        _ = await r.handler.handle(query, channel: .datagram, appAuditToken: token)
        #expect(r.checker.queries.count == 2, "both answers are remembered")
    }

    @Test("a name whose aliases are not blocked, or cannot be checked, is answered as it came", arguments: [DNSBlockCheckResult.allowed, .unavailable])
    func aNameWhoseAliasesAreNotBlockedIsAnswered(result: DNSBlockCheckResult) async throws {
        let r = aliasRig { $0.set("shop.tracker.example", result) }
        let reply = try #require(await r.handler.handle(DNS.query("metrics.shop.example"), channel: .datagram, appAuditToken: token))
        #expect(try DNSWireParser.parse(reply).answers.count == 3)
        #expect(r.log.events.map(\.outcome) == [.answered])
    }

    // MARK: telemetry

    @Test("a blocked query is logged with its rule and counted apart from answers")
    func blockedQueryIsLoggedWithTheRuleAndCountedApartFromAnswers() async throws {
        let log = EventLog()
        let r = blockingRig(log: log) { $0.set("tracker.example", self.blocked) }
        _ = await r.handler.handle(DNS.query("tracker.example"), channel: .datagram, appAuditToken: token)
        _ = await r.handler.handle(DNS.query("tracker.example", type: 65), channel: .stream, appAuditToken: token)
        _ = await r.handler.handle(DNS.query("fine.example"), channel: .datagram, appAuditToken: token)
        let events = log.events
        #expect(events.map(\.outcome) == [.blocked, .blocked, .answered])
        #expect(events[0].ruleID == "rule-1")
        #expect(events[0].groupID == "list-1")
        #expect(events[0].responseCode == 0)
        #expect(events[0].answerSummary == "A 0.0.0.0")
        #expect(events[0].message == "blocked by rule rule-1")
        #expect(events[0].queryType == "A")
        #expect(events[1].queryType == "HTTPS")
        #expect(events[1].answerSummary == nil)
        #expect(events[0].endpoint == nil)
        #expect(events[0].route == nil)
        #expect(events[2].ruleID == nil)

        let collector = DNSTelemetryCollector(clock: ManualClock())
        collector.setLoggingActive(true)
        for event in events {
            collector.queryBegan()
            collector.queryEnded(event)
        }
        let summary = collector.report().summaryMetrics
        #expect(summary.queryCount == 3)
        #expect(summary.blockedCount == 2)
        #expect(summary.answeredCount == 1)
        #expect(summary.failureCount == 0)
        #expect(DNSTelemetryCollector.role(of: events[0]) == DNSResolverRole.none, "a blocked query belongs to no resolver card")
        let records = collector.takeLogRecords()
        #expect(records.map(\.outcome) == [.blocked, .blocked, .answered])
        #expect(records[0].ruleID == "rule-1")
        #expect(records[0].groupID == "list-1")
        #expect(records[2].ruleID == nil)
        #expect(records[0].resolverRole == DNSResolverRole.none)
        #expect(records[0].resolver == nil)
        #expect((collector.report().primaryResolverMetrics?.completionCount ?? 0) == 1, "only the forwarded query is a resolver completion")
    }
}
