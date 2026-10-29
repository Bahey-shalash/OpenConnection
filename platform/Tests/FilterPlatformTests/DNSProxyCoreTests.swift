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

final class DNSProxyCoreTests: XCTestCase {
    private let token = Data(repeating: 7, count: 32)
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

    // MARK: answers and cache recording

    func testAnswerIsForwardedWithClientTransactionIDAndRecordedExactlyAsDelivered() async throws {
        let sink = RecordingSink()
        let h = handler(sink: sink)
        let query = DNS.query("App.Example", id: 0xBEEF)
        let reply = try await XCTUnwrapAsync(await h.handle(query, channel: .datagram, appAuditToken: token))
        XCTAssertEqual(DNS.id(reply), 0xBEEF)
        XCTAssertEqual(DNS.count(reply, at: 6), 1)
        XCTAssertEqual(sink.observations.count, 1)
        XCTAssertEqual(sink.observations[0].query, query)
        XCTAssertEqual(sink.observations[0].response, reply)
        XCTAssertEqual(sink.observations[0].appAuditToken, token)
        XCTAssertEqual(sink.observations[0].resolver, testResolver)
        let stats = h.statistics.snapshot
        XCTAssertEqual(stats.answered, 1)
        XCTAssertEqual(stats.observationsRecorded, 1)
    }

    func testObservationsReachTheServiceAttributionCacheWithTTLAndCNAMEChain() async throws {
        let me = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(me)
        let serviceClock = ManualClock()
        let service = DNSAttributionService(cache: try DNSHostnameCache(), networkID: "test", selection: .fullChain, clock: serviceClock)
        let sink = RecordingSink { observation in
            let envelope = DNSObservationEnvelope(
                appAuditToken: observation.appAuditToken, query: observation.query, response: observation.response,
                resolverHost: observation.resolver.host, resolverAddress: observation.resolver.host, resolverPort: observation.resolver.port,
                resolverTransport: DNSResolverTransport(rawValue: observation.resolver.kind.rawValue))
            return (try? await service.record(envelope)) != nil
        }
        let upstream = ScriptedUpstream { query in
            DNS.response(to: query, answers: [DNS.cname("www.shop.example", "edge.cdn.example", ttl: 120), DNS.a("edge.cdn.example", 44, ttl: 30)])
        }
        let h = handler(upstream, sink: sink)
        _ = await h.handle(DNS.query("www.shop.example"), channel: .stream, appAuditToken: me)
        XCTAssertEqual(h.statistics.snapshot.observationsRecorded, 1)
        let names = await service.verifiedHostnames(
            forAddress: "192.0.2.44", processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID)
        XCTAssertEqual(names, ["edge.cdn.example", "www.shop.example"])
        serviceClock.advance(by: 31)
        let later = await service.verifiedHostnames(
            forAddress: "192.0.2.44", processInstanceID: identity.subject.instanceID, userID: identity.subject.effectiveUserID)
        XCTAssertNil(later, "attribution must expire with the minimum TTL")
    }

    func testSinkIsSkippedWithoutTokenForOtherTypesAndForServerFailures() async throws {
        let sink = RecordingSink()
        let h = handler(sink: sink)
        _ = await h.handle(DNS.query("a.example"), channel: .stream, appAuditToken: nil)
        let mx = ScriptedUpstream { DNS.response(to: $0, answers: []) }
        let hm = handler(mx, sink: sink)
        _ = await hm.handle(DNS.query("a.example", type: 15), channel: .stream, appAuditToken: token)
        let fail = ScriptedUpstream { DNS.response(to: $0, answers: [], rcode: 2) }
        let hf = handler(fail, sink: sink)
        let reply = await hf.handle(DNS.query("a.example"), channel: .stream, appAuditToken: token)
        XCTAssertEqual(reply.map(DNS.rcode), 2, "an upstream SERVFAIL is passed through unchanged")
        XCTAssertTrue(sink.observations.isEmpty)
        XCTAssertEqual(h.statistics.snapshot.observationsSkipped, 1)
    }

    func testHangingOrFailingSinkNeverBlocksOrChangesTheAnswer() async throws {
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
        XCTAssertNotNil(reply)
        XCTAssertEqual(clock.uptime(), 0.05, "the answer came at the sink deadline, not after the sink's 5 seconds")
        XCTAssertEqual(h.statistics.snapshot.observationsFailed, 1)
        let refusing = handler(sink: RecordingSink { _ in false })
        let again = await refusing.handle(DNS.query("slow.example"), channel: .datagram, appAuditToken: token)
        XCTAssertNotNil(again)
        XCTAssertEqual(refusing.statistics.snapshot.observationsFailed, 1)
    }

    // MARK: truncation

    func testOversizedUDPAnswerIsTruncatedWithQuestionEchoedAndNotRecorded() async throws {
        let sink = RecordingSink()
        let upstream = ScriptedUpstream { self.manyAddresses($0, count: 60) }
        let h = handler(upstream, sink: sink)
        let query = DNS.query("BiG.Example", id: 0x0102)
        let reply = try await XCTUnwrapAsync(await h.handle(query, channel: .datagram, appAuditToken: token))
        XCTAssertLessThanOrEqual(reply.count, 512)
        XCTAssertNotEqual(DNS.flags(reply) & 0x0200, 0, "TC bit must tell the client to retry over TCP")
        XCTAssertEqual(DNS.id(reply), 0x0102)
        XCTAssertEqual(DNS.count(reply, at: 4), 1)
        XCTAssertEqual(DNS.count(reply, at: 6), 0)
        XCTAssertEqual(DNS.rcode(reply), 0)
        XCTAssertEqual(Array(reply[12...]), Array(query[12...]), "raw question bytes, including 0x20 casing, are echoed")
        XCTAssertTrue(sink.observations.isEmpty)
        XCTAssertEqual(h.statistics.snapshot.truncatedForClient, 1)
        // The same query over a stream gets the whole answer, which is then recorded.
        let full = try await XCTUnwrapAsync(await h.handle(query, channel: .stream, appAuditToken: token))
        XCTAssertEqual(DNS.count(full, at: 6), 60)
        XCTAssertEqual(sink.observations.count, 1)
    }

    func testEDNSBufferSizeControlsTruncationAndIsCappedByConfiguration() async throws {
        let upstream = ScriptedUpstream { self.manyAddresses($0, count: 40) }  // about 1 KB
        let big = try await XCTUnwrapAsync(await handler(upstream).handle(DNS.query("e.example", edns: 4096), channel: .datagram, appAuditToken: token))
        XCTAssertEqual(DNS.count(big, at: 6), 40, "a 4096-byte client buffer admits a 1 KB answer")
        let capped = try await XCTUnwrapAsync(
            await handler(upstream, payload: 600).handle(DNS.query("e.example", edns: 4096), channel: .datagram, appAuditToken: token))
        XCTAssertNotEqual(DNS.flags(capped) & 0x0200, 0)
        XCTAssertEqual(DNS.count(capped, at: 10), 1, "an EDNS query keeps an OPT record in the truncated reply")
        XCTAssertEqual(Array(capped.suffix(11).dropFirst(3).prefix(2)), DNS.u16(600), "advertised size is our cap, not the client's")
    }

    // MARK: malformed and unsupported input

    func testShortPacketsAndResponsesAreDroppedWithoutAReply() async {
        let h = handler()
        for packet in [Data(), Data([1]), Data(repeating: 0, count: 11)] {
            let reply = await h.handle(packet, channel: .datagram, appAuditToken: token)
            XCTAssertNil(reply)
        }
        var response = DNS.query("x.example")
        response[2] |= 0x80
        let none = await h.handle(response, channel: .datagram, appAuditToken: token)
        XCTAssertNil(none, "a packet claiming to be a response is never answered")
        XCTAssertEqual(h.statistics.snapshot.dropped, 4)
    }

    func testMalformedQueriesGetFormatErrorWithTheirTransactionID() async throws {
        let h = handler()
        // Header promises a question that the packet does not contain.
        var broken = DNS.query("x.example", id: 0x7777)
        broken.removeLast(6)
        let reply = try await XCTUnwrapAsync(await h.handle(broken, channel: .datagram, appAuditToken: token))
        XCTAssertEqual(DNS.id(reply), 0x7777)
        XCTAssertEqual(DNS.rcode(reply), 1)
        XCTAssertNotEqual(DNS.flags(reply) & 0x8000, 0)
        XCTAssertNotEqual(DNS.flags(reply) & 0x0080, 0)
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
            XCTAssertEqual(formerr.map(DNS.rcode), 1)
        }
        XCTAssertEqual(h.statistics.snapshot.formatErrors, 6)
    }

    func testUnsupportedOpcodeAndZoneTransfersAreAnsweredNotForwarded() async throws {
        let upstream = ScriptedUpstream.answering()
        let h = handler(upstream)
        let notify = await h.handle(DNS.query("z.example", flags: 0x2000), channel: .stream, appAuditToken: token)
        XCTAssertEqual(notify.map(DNS.rcode), 4)
        let axfr = await h.handle(DNS.query("z.example", type: 252), channel: .stream, appAuditToken: token)
        XCTAssertEqual(axfr.map(DNS.rcode), 5)
        let ixfr = await h.handle(DNS.query("z.example", type: 251), channel: .stream, appAuditToken: token)
        XCTAssertEqual(ixfr.map(DNS.rcode), 5)
        XCTAssertTrue(upstream.received.isEmpty)
    }

    // MARK: upstream failure

    func testUpstreamTimeoutAndTotalFailureBecomeServerFailureKeepingIDQuestionAndEDNS() async throws {
        for error in [ResolverError.timeout, ResolverError.allResolversFailed, ResolverError.transport("boom")] {
            let h = handler(ScriptedUpstream { _ in throw error })
            let query = DNS.query("down.example", id: 0x1111, edns: 1400)
            let reply = try await XCTUnwrapAsync(await h.handle(query, channel: .datagram, appAuditToken: token))
            XCTAssertEqual(DNS.rcode(reply), 2)
            XCTAssertEqual(DNS.id(reply), 0x1111)
            XCTAssertEqual(DNS.count(reply, at: 4), 1)
            XCTAssertEqual(DNS.count(reply, at: 10), 1)
            XCTAssertEqual(h.statistics.snapshot.serverFailures, 1)
        }
    }

    func testUpstreamAnswerForADifferentQueryIsNeverRelayed() async throws {
        let wrongID = handler(ScriptedUpstream { DNS.response(to: $0, answers: [DNS.a("x.example", 1)], id: 0x0001) })
        let one = await wrongID.handle(DNS.query("x.example", id: 0x9999), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(one.map(DNS.rcode), 2)
        let wrongQuestion = handler(ScriptedUpstream { _ in DNS.response(to: DNS.query("other.example", id: 0x9999), answers: [DNS.a("other.example", 1)]) })
        let two = await wrongQuestion.handle(DNS.query("x.example", id: 0x9999), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(two.map(DNS.rcode), 2)
        let garbage = handler(ScriptedUpstream { _ in Data([1, 2, 3]) })
        let three = await garbage.handle(DNS.query("x.example"), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(three.map(DNS.rcode), 2)
        var tcBit = DNS.response(to: DNS.query("x.example", id: 5), answers: [])
        tcBit[2] |= 0x02
        let truncatedUpstream = tcBit
        let four = await handler(ScriptedUpstream { _ in truncatedUpstream }).handle(DNS.query("x.example", id: 5), channel: .datagram, appAuditToken: token)
        XCTAssertEqual(four.map(DNS.rcode), 2, "the resolver must have completed truncation over TCP; a TC answer is never relayed as data")
    }

    func testCancelledQueryProducesNoReply() async {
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
        XCTAssertNil(result)
    }

    // MARK: wire helpers

    func testStreamFrameBufferHandlesSplitCoalescedAndInvalidFraming() throws {
        let first = DNS.query("a.example", id: 1)
        let second = DNS.query("b.example", id: 2)
        let stream = try XCTUnwrap(DNSStreamFrameBuffer.encode(first)) + XCTUnwrap(DNSStreamFrameBuffer.encode(second))
        var buffer = DNSStreamFrameBuffer()
        XCTAssertEqual(try buffer.append(stream.prefix(1)), [])  // split length prefix
        XCTAssertEqual(try buffer.append(stream.dropFirst(1).prefix(5)), [])
        let rest = try buffer.append(stream.dropFirst(6))
        XCTAssertEqual(rest, [first, second])
        XCTAssertEqual(buffer.bufferedByteCount, 0)
        var byByte = DNSStreamFrameBuffer()
        var collected: [Data] = []
        for byte in stream { collected += try byByte.append(Data([byte])) }
        XCTAssertEqual(collected, [first, second])
        var bad = DNSStreamFrameBuffer()
        XCTAssertThrowsError(try bad.append(Data([0, 5, 1, 2, 3, 4, 5]))) { XCTAssertEqual($0 as? DNSStreamFrameBuffer.FrameError, .invalidLength) }
        var zero = DNSStreamFrameBuffer()
        XCTAssertThrowsError(try zero.append(Data([0, 0])))
        XCTAssertNil(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 11)))
        XCTAssertNil(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 65_536)))
        XCTAssertNotNil(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 65_535)))
    }

    func testQuestionBytesRejectsPointersAndTruncation() {
        let query = DNS.query("Mixed.Case.Example")
        XCTAssertEqual(DNSReplyBuilder.questionBytes(in: query), Data(query[12...]))
        var pointer = query
        pointer[12] = 0xC0
        XCTAssertNil(DNSReplyBuilder.questionBytes(in: pointer))
        for cut in 12..<(query.count - 1) { XCTAssertNil(DNSReplyBuilder.questionBytes(in: query.prefix(cut)), "cut at \(cut)") }
        XCTAssertNil(DNSReplyBuilder.errorReply(to: Data([1, 2, 3]), code: .formatError))
    }
}

func XCTUnwrapAsync<T>(_ expression: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let value = try await expression()
    return try XCTUnwrap(value, file: file, line: line)
}
