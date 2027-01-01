import Clocks
import DNSResolver
import Foundation
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSProxyEngine`: the flows the proxy accepts, over fake datagram and stream flows that the test drives and a `ManualClock` where a
/// flow waits on its idle timer. `eventually` is a hang guard: it ends a wait that a regression made endless.
struct DNSProxyEngineTests {
    private let token = Data(repeating: 9, count: 32)
    private func engine(
        _ upstream: ScriptedUpstream = .answering(), sink: RecordingSink? = RecordingSink(), limits: DNSProxyLimits = DNSProxyLimits(idleTimeout: 5),
        clock: any WallClock = SystemClock()
    ) -> DNSProxyEngine {
        DNSProxyEngine(handler: DNSQueryHandler(upstream: upstream, sink: sink, maximumUDPPayload: 1232, clock: clock), limits: limits, clock: clock)
    }
    /// Yields until `condition` holds; false when it still does not after `timeout` seconds of real time (a regression made it endless).
    private func eventually(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let end = DispatchTime.now() + timeout
        while DispatchTime.now() < end {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    // MARK: UDP

    @Test("UDP queries are answered to their own peers even when batched")
    func udpQueriesAreAnsweredToTheirOwnPeersEvenWhenBatched() async throws {
        let engine = engine()
        let flow = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push([(DNS.query("one.example", id: 1), 100), (DNS.query("two.example", id: 2), 200)])
        let ok = await eventually { flow.writes.count == 2 }
        #expect(ok)
        let byPeer = Dictionary(uniqueKeysWithValues: flow.writes.map { ($0.1, DNS.id($0.0)) })
        #expect(byPeer == [100: 1, 200: 2])
        flow.fail()
        await engine.waitForFlows()
        #expect(flow.isClosed)
        #expect(engine.activeFlowCount == 0)
    }

    @Test("UDP truncation then a TCP retry delivers the full answer and records once")
    func udpTruncationThenTCPRetryDeliversFullAnswerAndRecordsOnce() async throws {
        let sink = RecordingSink()
        let upstream = ScriptedUpstream { query in
            let host = DNSNameFixture.firstQuestionName(query)
            return DNS.response(to: query, answers: (0..<50).map { DNS.a(host, UInt8($0)) })
        }
        let engine = engine(upstream, sink: sink)
        let udp = FakeDatagramFlow()
        let tcp = FakeStreamFlow()
        #expect(engine.acceptDatagramFlow(udp, appAuditToken: token))
        let query = DNS.query("large.example", id: 0x0A0B)
        udp.push([(query, 1)])
        let gotUDP = await eventually { udp.writes.count == 1 }
        #expect(gotUDP)
        #expect(DNS.flags(udp.writes[0].0) & 0x0200 != 0)
        #expect(sink.observations.count == 0)
        // The client now retries the same question over TCP, like a real stub resolver.
        #expect(engine.acceptStreamFlow(tcp, appAuditToken: token))
        tcp.push(try #require(DNSStreamFrameBuffer.encode(query)))
        let gotTCP = await eventually { tcp.replies.count == 1 }
        #expect(gotTCP)
        #expect(DNS.count(tcp.replies[0], at: 6) == 50)
        #expect(DNS.flags(tcp.replies[0]) & 0x0200 == 0)
        #expect(sink.observations.count == 1)
        await engine.stop()
    }

    @Test("a UDP flow closes when idle and an open failure is clean")
    func udpFlowClosesWhenIdleAndOpenFailureIsClean() async throws {
        let clock = ManualClock()
        let engine = engine(limits: DNSProxyLimits(idleTimeout: 0.15), clock: clock)
        let flow = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(flow, appAuditToken: token))
        await clock.waitForSleepers(1)
        clock.advance(by: 0.2)
        await engine.waitForFlows()
        #expect(flow.isClosed, "an idle flow must be closed by the proxy")
        let failing = FakeDatagramFlow()
        failing.openError = NSError(domain: "fake", code: 9)
        #expect(engine.acceptDatagramFlow(failing, appAuditToken: token))
        await engine.waitForFlows()
        #expect(failing.isClosed)
        #expect(engine.activeFlowCount == 0)
    }

    @Test("UDP overload drops excess queries instead of growing without bound")
    func udpOverloadDropsExcessQueriesInsteadOfGrowingWithoutBound() async throws {
        let gate = AsyncGate()
        let upstream = ScriptedUpstream { query in
            await gate.wait()
            return DNS.response(to: query, answers: [])
        }
        let engine = engine(upstream, limits: DNSProxyLimits(maximumQueriesInFlightPerFlow: 2, idleTimeout: 5))
        let flow = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push((1...5).map { (DNS.query("q\($0).example", id: UInt16($0)), $0) })
        let dropped = await eventually { engine.handler.statistics.snapshot.overloaded == 3 }
        #expect(dropped)
        await gate.open()
        let answered = await eventually { flow.writes.count == 2 }
        #expect(answered)
        await engine.stop()
    }

    // MARK: TCP

    @Test("TCP pipelined queries split across reads are all answered")
    func tcpPipelinedQueriesSplitAcrossReadsAreAllAnswered() async throws {
        let engine = engine()
        let flow = FakeStreamFlow()
        #expect(engine.acceptStreamFlow(flow, appAuditToken: token))
        let stream =
            try #require(DNSStreamFrameBuffer.encode(DNS.query("a.example", id: 1))) + #require(DNSStreamFrameBuffer.encode(DNS.query("b.example", id: 2)))
        flow.push(stream.prefix(1))
        flow.push(stream.dropFirst(1).prefix(20))
        flow.push(stream.dropFirst(21))
        let both = await eventually { flow.replies.count == 2 }
        #expect(both)
        #expect(Set(flow.replies.map(DNS.id)) == [1, 2])
        await engine.stop()
        #expect(flow.isClosed)
    }

    @Test("TCP malformed framing closes the flow and is counted")
    func tcpMalformedFramingClosesTheFlowAndIsCounted() async throws {
        let engine = engine()
        let flow = FakeStreamFlow()
        #expect(engine.acceptStreamFlow(flow, appAuditToken: token))
        flow.push(Data([0, 3, 1, 2, 3]))
        await engine.waitForFlows()
        #expect(flow.isClosed)
        #expect(engine.handler.statistics.snapshot.malformedStreams == 1)
        #expect(flow.replies.isEmpty)
    }

    @Test("a TCP client half-close still gets the in-flight answers")
    func tcpClientHalfCloseStillGetsInFlightAnswers() async throws {
        let gate = AsyncGate()
        let upstream = ScriptedUpstream { query in
            await gate.wait()
            return DNS.response(to: query, answers: [DNS.a("late.example", 5)])
        }
        let engine = engine(upstream)
        let flow = FakeStreamFlow()
        #expect(engine.acceptStreamFlow(flow, appAuditToken: token))
        flow.push(try #require(DNSStreamFrameBuffer.encode(DNS.query("late.example", id: 7))))
        flow.endOfStream()
        await until("the query reaches the resolver") { upstream.received.count == 1 }
        #expect(!flow.isClosed, "flow must stay open until the pending answer is written")
        await gate.open()
        await engine.waitForFlows()
        #expect(flow.replies.map(DNS.id) == [7])
        #expect(flow.isClosed)
        #expect(flow.writesBeforeClose == 1, "the flow was closed only after the pending answer was written")
    }

    // MARK: limits and stop

    @Test("the flow limit and a stop reject new flows so the system handles them")
    func flowLimitAndStopRejectNewFlowsSoTheSystemHandlesThem() async throws {
        let engine = engine(limits: DNSProxyLimits(maximumFlows: 2, idleTimeout: 5))
        let first = FakeDatagramFlow()
        let second = FakeStreamFlow()
        let third = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(first, appAuditToken: nil))
        #expect(engine.acceptStreamFlow(second, appAuditToken: nil))
        #expect(!engine.acceptDatagramFlow(third, appAuditToken: nil))
        await engine.stop()
        #expect(first.isClosed)
        #expect(second.isClosed)
        #expect(engine.activeFlowCount == 0)
        #expect(!engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: nil))
    }

    /// Without it one program that opens flows and leaves them open takes the name lookups of the whole Mac away.
    @Test("a program at its flow limit leaves room for the others, and gets a place back when a flow ends")
    func aProgramAtItsFlowLimitLeavesRoomForTheOthers() async throws {
        let engine = engine(limits: DNSProxyLimits(maximumFlows: 4, maximumFlowsPerProgram: 2, idleTimeout: 5))
        let greedy = Data(repeating: 7, count: 32)
        let first = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(first, appAuditToken: greedy))
        #expect(engine.acceptStreamFlow(FakeStreamFlow(), appAuditToken: greedy))
        #expect(!engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: greedy))
        #expect(engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: token))
        first.close(nil)
        let ended = await eventually { engine.activeFlowCount == 2 }
        #expect(ended)
        #expect(engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: greedy))
        #expect(!engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: greedy))
        await engine.stop()
    }

    /// Every process has its own audit token, so the limit of one program does not hold for a program that runs as several.
    @Test("a program that runs as several processes leaves room for the others")
    func aProgramOfSeveralProcessesLeavesRoomForTheOthers() async throws {
        let limits = DNSProxyLimits(maximumFlows: 32, maximumFlowsPerProgram: 16, idleTimeout: 5)
        let engine = engine(limits: limits)
        func opened(by process: UInt8) -> Int {
            (0..<limits.maximumFlows).count { _ in engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: Data(repeating: process, count: 32)) }
        }
        #expect(opened(by: 1) == limits.maximumFlowsPerProgram, "a program alone gets all that one may have")
        #expect(opened(by: 2) > 0)
        #expect(opened(by: 3) > 0)
        #expect(engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: token), "a program without any flow still gets one")
        await engine.stop()
    }

    /// The proxy runs all day with some flows always open: a watch that wakes every second for each of them keeps the Mac awake for nothing.
    @Test("the idle watch sleeps until the flow could be idle, and traffic moves that moment")
    func theIdleWatchSleepsUntilTheFlowCouldBeIdle() async throws {
        let clock = ManualClock()
        let engine = engine(limits: DNSProxyLimits(idleTimeout: 30), clock: clock)
        let flow = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(flow, appAuditToken: token))
        await clock.waitForSleepers(1)
        clock.advance(by: 20)
        #expect(clock.sleeperCount == 1, "still the first sleep")
        flow.push([(DNS.query("active.example"), 1)])
        let answered = await eventually { flow.writes.count == 1 }
        #expect(answered)
        clock.advance(by: 10)
        await clock.waitForSleepers(1)
        #expect(!flow.isClosed, "thirty seconds after it opened, but only ten after its last query")
        clock.advance(by: 20)
        await engine.waitForFlows()
        #expect(flow.isClosed)
    }

    @Test("a stop cancels queries stuck in the resolver")
    func stopCancelsQueriesStuckInTheResolver() async throws {
        let clock = ManualClock()
        let upstream = ScriptedUpstream { _ in
            try await clock.sleep(for: 60)
            return Data()
        }
        let engine = engine(upstream, clock: clock)
        let flow = FakeDatagramFlow()
        #expect(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push([(DNS.query("stuck.example"), 1)])
        await clock.waitForSleepers(2)  // the flow's idle watch and the stuck query
        await engine.stop()  // returns only once the query has ended, so the clock was never moved
        #expect(flow.writes.isEmpty, "a cancelled query must not produce a late reply")
    }

    /// A program that keeps one socket for all its lookups, such as a resolver on this Mac, holds its flow open for days.
    @Test("a flow keeps nothing of the queries it is done with", arguments: [DNSChannel.datagram, .stream])
    func flowKeepsNothingOfTheQueriesItIsDoneWith(channel: DNSChannel) async throws {
        let count = 50_000
        let engine = engine(limits: DNSProxyLimits(maximumQueriesInFlightPerFlow: count, idleTimeout: 600))
        // A bare header that says it is an answer, which is dropped at once.
        let message = Data([0, 1, 0x80, 0] + [UInt8](repeating: 0, count: 8))
        let datagrams = FakeDatagramFlow()
        let stream = FakeStreamFlow()
        let before = blocksInUse()
        if channel == .datagram {
            #expect(engine.acceptDatagramFlow(datagrams, appAuditToken: token))
            datagrams.push(Array(repeating: (message, 1), count: count))
        } else {
            #expect(engine.acceptStreamFlow(stream, appAuditToken: token))
            let frame = try #require(DNSStreamFrameBuffer.encode(message))
            stream.push(Data(Array(repeating: frame, count: count).joined()))
        }
        await until("every query to be done") { engine.handler.statistics.snapshot.dropped == count }
        // Other tests use memory at the same time, but far less than one block for each query.
        await until("the memory of the queries to be freed") { blocksInUse() < before + count / 2 }
        #expect(engine.activeFlowCount == 1)
        await engine.stop()
    }
    private func blocksInUse() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &statistics)
        return Int(statistics.blocks_in_use)
    }
}
