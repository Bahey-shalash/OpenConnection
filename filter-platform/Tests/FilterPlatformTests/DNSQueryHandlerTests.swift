import Clocks
import DNSResolver
import Foundation
import PolicyService
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSQueryHandler`: one query in, one answer out. The upstream is a `ScriptedUpstream`, the attribution sink a `RecordingSink`, and time
/// a `ManualClock` wherever a test waits on a timer. The blocking path is in `DNSQueryHandlerTests+Blocking`, the telemetry events in
/// `DNSQueryHandlerTests+Telemetry`, and the attribution service behind a real sink in `DNSQueryHandlerIntegrationTests`.
struct DNSQueryHandlerTests {
    let token = Data(repeating: 7, count: 32)
    private func handler(
        _ upstream: ScriptedUpstream = .answering(), sink: RecordingSink? = RecordingSink(), payload: Int = 1232, sinkTimeout: TimeInterval = 0.25,
        clock: any WallClock = SystemClock()
    ) -> DNSQueryHandler {
        DNSQueryHandler(upstream: upstream, sink: sink, maximumUDPPayload: payload, sinkTimeout: sinkTimeout, clock: clock)
    }
    private func manyAddresses(_ query: Data, count: Int) -> Data {
        let host = DNSNameFixture.firstQuestionName(query)
        return DNS.response(to: query, answers: (0..<count).map { DNS.a(host, UInt8($0 % 250)) })
    }

    private let system = try! ResolverEndpoint(kind: .udp, host: "198.51.100.1")
    private let encrypted = try! ResolverEndpoint(kind: .tls, host: "192.0.2.10", serverName: "dot.example")

    // MARK: answers and cache recording

    @Test("an answer is forwarded with the client's transaction ID and recorded exactly as delivered")
    func answerIsForwardedWithClientTransactionIDAndRecordedExactlyAsDelivered() async throws {
        let sink = RecordingSink()
        let h = handler(sink: sink)
        let query = DNS.query("App.Example", id: 0xBEEF)
        let reply = try #require(await h.handle(query, channel: .datagram, appAuditToken: token))
        #expect(DNS.id(reply) == 0xBEEF)
        #expect(DNS.count(reply, at: 6) == 1)
        #expect(sink.observations.count == 1)
        #expect(sink.observations[0].query == query)
        #expect(sink.observations[0].response == reply)
        #expect(sink.observations[0].appAuditToken == token)
        #expect(sink.observations[0].resolver == testResolver)
        let stats = h.statistics.snapshot
        #expect(stats.answered == 1)
        #expect(stats.observationsRecorded == 1)
    }

    @Test("the sink is skipped without a token, for other types and for server failures")
    func sinkIsSkippedWithoutTokenForOtherTypesAndForServerFailures() async throws {
        let sink = RecordingSink()
        let h = handler(sink: sink)
        _ = await h.handle(DNS.query("a.example"), channel: .stream, appAuditToken: nil)
        let mx = ScriptedUpstream { DNS.response(to: $0, answers: []) }
        let hm = handler(mx, sink: sink)
        _ = await hm.handle(DNS.query("a.example", type: 15), channel: .stream, appAuditToken: token)
        let fail = ScriptedUpstream { DNS.response(to: $0, answers: [], rcode: 2) }
        let hf = handler(fail, sink: sink)
        let reply = await hf.handle(DNS.query("a.example"), channel: .stream, appAuditToken: token)
        #expect(reply.map(DNS.rcode) == 2, "an upstream SERVFAIL is passed through unchanged")
        #expect(sink.observations.isEmpty)
        #expect(h.statistics.snapshot.observationsSkipped == 1)
    }

    @Test("a hanging or failing sink never blocks or changes the answer")
    func hangingOrFailingSinkNeverBlocksOrChangesTheAnswer() async throws {
        let clock = ManualClock()
        let hanging = RecordingSink { _ in
            (try? await clock.sleep(for: 5))
            return true
        }
        let h = handler(sink: hanging, sinkTimeout: 0.05, clock: clock)
        let query = Task { await h.handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(2)  // the hanging sink and the handler's deadline for it
        clock.advance(by: 0.05)
        let reply = await query.value
        #expect(reply != nil)
        #expect(clock.uptime() == 0.05, "the answer came at the sink deadline, not after the sink's 5 seconds")
        #expect(h.statistics.snapshot.observationsFailed == 1)
        let refusing = handler(sink: RecordingSink { _ in false })
        let again = await refusing.handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: token)
        #expect(again != nil)
        #expect(refusing.statistics.snapshot.observationsFailed == 1)
    }

    /// The real sink ends at its own deadlines, first for the handshake and then for the request, whether or not its task is cancelled.
    @Test("the answer does not wait for a sink that ignores its cancellation")
    func answerDoesNotWaitForASinkThatIgnoresItsCancellation() async throws {
        let clock = ManualClock()
        let gate = AsyncGate()
        let deaf = RecordingSink { _ in
            await gate.wait()
            return true
        }
        let h = handler(sink: deaf, clock: clock)
        let ended = Ended()
        let query = Task {
            defer { ended.set() }
            return await h.handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: self.token)
        }
        await clock.waitForSleepers(1)
        clock.advance(by: 0.25)
        await until("the answer") { ended.isSet }
        await gate.open()
        #expect(await query.value != nil)
        #expect(h.statistics.snapshot.observationsFailed == 1)
        #expect(h.statistics.snapshot.observationsRecorded == 0)
    }

    /// Pins invariants.md N21: with the active profile set to "encryption off" the sink still receives the exchange.
    @Test("a query on the system route is still attributed")
    func queriesOnTheSystemRouteAreStillAttributed() async throws {
        let table = DNSRoutingTable(base: .encrypted(primary: encrypted, secondary: nil), profiles: ["travel": .encryptionOff])
        let routes = RouteLog()
        let router = DNSRoutedUpstream(table: table, activeProfile: "travel", systemResolvers: (system, nil)) { primary, _ in
            routes.add(primary)
            return ScriptedUpstream.answering(33)
        }
        let sink = RecordingSink()
        let handler = DNSQueryHandler(upstream: router, sink: sink)
        let query = DNS.query("intranet.example", id: 0x1234)
        let answer = await handler.handle(query, channel: .datagram, appAuditToken: token)
        let reply = try #require(answer)
        #expect(DNS.rcode(reply) == 0)
        #expect(routes.all == [system], "the query went to the system resolver, not the encrypted one")
        #expect(sink.observations.count == 1)
        #expect(sink.observations.first?.appAuditToken == token)
        #expect(sink.observations.first?.query == query)
        #expect(sink.observations.first?.response == reply)
    }

    // MARK: truncation

    @Test("an oversized UDP answer is truncated with the question echoed and is not recorded")
    func oversizedUDPAnswerIsTruncatedWithQuestionEchoedAndNotRecorded() async throws {
        let sink = RecordingSink()
        let upstream = ScriptedUpstream { self.manyAddresses($0, count: 60) }
        let h = handler(upstream, sink: sink)
        let query = DNS.query("BiG.Example", id: 0x0102)
        let reply = try #require(await h.handle(query, channel: .datagram, appAuditToken: token))
        #expect(reply.count <= 512)
        #expect(DNS.flags(reply) & 0x0200 != 0, "TC bit must tell the client to retry over TCP")
        #expect(DNS.id(reply) == 0x0102)
        #expect(DNS.count(reply, at: 4) == 1)
        #expect(DNS.count(reply, at: 6) == 0)
        #expect(DNS.rcode(reply) == 0)
        #expect(Array(reply[12...]) == Array(query[12...]), "raw question bytes, including 0x20 casing, are echoed")
        #expect(sink.observations.isEmpty)
        #expect(h.statistics.snapshot.truncatedForClient == 1)
        // The same query over a stream gets the whole answer, which is then recorded.
        let full = try #require(await h.handle(query, channel: .stream, appAuditToken: token))
        #expect(DNS.count(full, at: 6) == 60)
        #expect(sink.observations.count == 1)
    }

    @Test("the EDNS buffer size controls truncation and is capped by the configuration")
    func ednsBufferSizeControlsTruncationAndIsCappedByConfiguration() async throws {
        let upstream = ScriptedUpstream { self.manyAddresses($0, count: 40) }  // about 1 KB
        let big = try #require(await handler(upstream).handle(DNS.query("e.example", edns: 4096), channel: .datagram, appAuditToken: token))
        #expect(DNS.count(big, at: 6) == 40, "a 4096-byte client buffer admits a 1 KB answer")
        let capped = try #require(await handler(upstream, payload: 600).handle(DNS.query("e.example", edns: 4096), channel: .datagram, appAuditToken: token))
        #expect(DNS.flags(capped) & 0x0200 != 0)
        #expect(DNS.count(capped, at: 10) == 1, "an EDNS query keeps an OPT record in the truncated reply")
        #expect(Array(capped.suffix(11).dropFirst(3).prefix(2)) == DNS.u16(600), "advertised size is our cap, not the client's")
    }

    // MARK: malformed and unsupported input

    @Test("short packets and responses are dropped without a reply")
    func shortPacketsAndResponsesAreDroppedWithoutAReply() async {
        let h = handler()
        for packet in [Data(), Data([1]), Data(repeating: 0, count: 11)] {
            let reply = await h.handle(packet, channel: .datagram, appAuditToken: token)
            #expect(reply == nil)
        }
        var response = DNS.query("x.example")
        response[2] |= 0x80
        let none = await h.handle(response, channel: .datagram, appAuditToken: token)
        #expect(none == nil, "a packet claiming to be a response is never answered")
        #expect(h.statistics.snapshot.dropped == 4)
    }

    @Test("malformed queries get a format error with their transaction ID")
    func malformedQueriesGetFormatErrorWithTheirTransactionID() async throws {
        let h = handler()
        // Header promises a question that the packet does not contain.
        var broken = DNS.query("x.example", id: 0x7777)
        broken.removeLast(6)
        let reply = try #require(await h.handle(broken, channel: .datagram, appAuditToken: token))
        #expect(DNS.id(reply) == 0x7777)
        #expect(DNS.rcode(reply) == 1)
        #expect(DNS.flags(reply) & 0x8000 != 0)
        #expect(DNS.flags(reply) & 0x0080 != 0)
        // Compression loop, trailing bytes, zero and two questions, TC set on a query, an answer in a query.
        let loop = Data(DNS.u16(1) + DNS.u16(0x0100) + DNS.u16(1) + [0, 0, 0, 0, 0, 0] + [0xC0, 12, 0, 1, 0, 1])
        var trailing = DNS.query("x.example")
        trailing.append(0)
        var noQuestion = DNS.query("x.example")
        noQuestion[5] = 0
        var two = DNS.query("x.example")
        two[5] = 2
        let truncatedQuery = DNS.query("x.example", flags: 0x0300)
        for packet in [loop, trailing, noQuestion, two, truncatedQuery] {
            let formerr = await h.handle(packet, channel: .datagram, appAuditToken: token)
            #expect(formerr.map(DNS.rcode) == 1)
        }
        #expect(h.statistics.snapshot.formatErrors == 6)
    }

    @Test("an unsupported opcode and zone transfers are answered, not forwarded")
    func unsupportedOpcodeAndZoneTransfersAreAnsweredNotForwarded() async throws {
        let upstream = ScriptedUpstream.answering()
        let h = handler(upstream)
        let notify = await h.handle(DNS.query("z.example", flags: 0x2000), channel: .stream, appAuditToken: token)
        #expect(notify.map(DNS.rcode) == 4)
        let axfr = await h.handle(DNS.query("z.example", type: 252), channel: .stream, appAuditToken: token)
        #expect(axfr.map(DNS.rcode) == 5)
        let ixfr = await h.handle(DNS.query("z.example", type: 251), channel: .stream, appAuditToken: token)
        #expect(ixfr.map(DNS.rcode) == 5)
        #expect(upstream.received.isEmpty)
    }

    // MARK: upstream failure

    @Test(
        "an upstream timeout or total failure becomes a server failure keeping the ID, the question and EDNS",
        arguments: [ResolverError.timeout, .allResolversFailed, .transport("boom")])
    func upstreamTimeoutAndTotalFailureBecomeServerFailureKeepingIDQuestionAndEDNS(error: ResolverError) async throws {
        let h = handler(ScriptedUpstream { _ in throw error })
        let query = DNS.query("down.example", id: 0x1111, edns: 1400)
        let reply = try #require(await h.handle(query, channel: .datagram, appAuditToken: token))
        #expect(DNS.rcode(reply) == 2)
        #expect(DNS.id(reply) == 0x1111)
        #expect(DNS.count(reply, at: 4) == 1)
        #expect(DNS.count(reply, at: 10) == 1)
        #expect(h.statistics.snapshot.serverFailures == 1)
    }

    @Test("an upstream answer for a different query is never relayed")
    func upstreamAnswerForADifferentQueryIsNeverRelayed() async throws {
        let wrongID = handler(ScriptedUpstream { DNS.response(to: $0, answers: [DNS.a("x.example", 1)], id: 0x0001) })
        let one = await wrongID.handle(DNS.query("x.example", id: 0x9999), channel: .datagram, appAuditToken: token)
        #expect(one.map(DNS.rcode) == 2)
        let wrongQuestion = handler(ScriptedUpstream { _ in DNS.response(to: DNS.query("other.example", id: 0x9999), answers: [DNS.a("other.example", 1)]) })
        let two = await wrongQuestion.handle(DNS.query("x.example", id: 0x9999), channel: .datagram, appAuditToken: token)
        #expect(two.map(DNS.rcode) == 2)
        let garbage = handler(ScriptedUpstream { _ in Data([1, 2, 3]) })
        let three = await garbage.handle(DNS.query("x.example"), channel: .datagram, appAuditToken: token)
        #expect(three.map(DNS.rcode) == 2)
        var tcBit = DNS.response(to: DNS.query("x.example", id: 5), answers: [])
        tcBit[2] |= 0x02
        let truncatedUpstream = tcBit
        let four = await handler(ScriptedUpstream { _ in truncatedUpstream }).handle(DNS.query("x.example", id: 5), channel: .datagram, appAuditToken: token)
        #expect(four.map(DNS.rcode) == 2, "the resolver must have completed truncation over TCP; a TC answer is never relayed as data")
    }

    @Test("a cancelled query produces no reply")
    func cancelledQueryProducesNoReply() async {
        let clock = ManualClock()
        let upstream = ScriptedUpstream { _ in
            try await clock.sleep(for: 30)
            return Data()
        }
        let h = handler(upstream, clock: clock)
        let task = Task { await h.handle(DNS.query("x.example"), channel: .datagram, appAuditToken: self.token) }
        await clock.waitForSleepers(1)
        task.cancel()
        let result = await task.value
        #expect(result == nil)
    }
}

private final class RouteLog: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [ResolverEndpoint] = []
    func add(_ endpoint: ResolverEndpoint) { lock.withLock { routes.append(endpoint) } }
    var all: [ResolverEndpoint] { lock.withLock { routes } }
}
