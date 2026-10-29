import XCTest
import Clocks
import Foundation
import DNSResolver
import PortsTestSupport
@testable import DNSProxyCore
@testable import FilterPlatform

/// Datagram flow driven entirely by the test: scripted reads, captured writes.
final class FakeDatagramFlow: DNSDatagramIO, @unchecked Sendable {
    typealias Peer = Int
    private let lock = NSLock()
    private var reads: [CheckedContinuation<[(Data, Int)], Error>] = []
    private var queued: [Result<[(Data, Int)], Error>] = []
    private(set) var written: [(Data, Int)] = []
    private(set) var closed = false
    var openError: Error?
    func open() async throws { if let openError { throw openError } }
    func push(_ datagrams: [(Data, Int)]) { deliver(.success(datagrams)) }
    func fail() { deliver(.failure(NSError(domain: "fake", code: 1))) }
    private func deliver(_ result: Result<[(Data, Int)], Error>) {
        lock.lock()
        if let waiting = reads.first {
            reads.removeFirst()
            lock.unlock()
            waiting.resume(with: result)
        } else {
            queued.append(result)
            lock.unlock()
        }
    }
    func read() async throws -> [(Data, Int)] {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: NSError(domain: "fake", code: 2))
                return
            }
            if !queued.isEmpty {
                let next = queued.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
                return
            }
            reads.append(continuation)
            lock.unlock()
        }
    }
    func write(_ data: Data, to peer: Int) async throws { lock.withLock { written.append((data, peer)) } }
    func close(_ error: Error?) {
        lock.lock()
        closed = true
        let waiting = reads
        reads.removeAll()
        lock.unlock()
        for continuation in waiting { continuation.resume(throwing: NSError(domain: "fake", code: 3)) }
    }
    var writes: [(Data, Int)] {
        lock.lock()
        defer { lock.unlock() }
        return written
    }
    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
}
final class FakeStreamFlow: DNSStreamIO, @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [CheckedContinuation<Data, Error>] = []
    private var queued: [Result<Data, Error>] = []
    private var chunks: [Data] = []
    private var writesAtFirstClose: Int?
    private(set) var closed = false
    func open() async throws {}
    func push(_ data: Data) { deliver(.success(data)) }
    func endOfStream() { deliver(.success(Data())) }
    private func deliver(_ result: Result<Data, Error>) {
        lock.lock()
        if let waiting = reads.first {
            reads.removeFirst()
            lock.unlock()
            waiting.resume(with: result)
        } else {
            queued.append(result)
            lock.unlock()
        }
    }
    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if closed {
                lock.unlock()
                continuation.resume(throwing: NSError(domain: "fake", code: 2))
                return
            }
            if !queued.isEmpty {
                let next = queued.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
                return
            }
            reads.append(continuation)
            lock.unlock()
        }
    }
    func write(_ data: Data) async throws { lock.withLock { chunks.append(data) } }
    func close(_ error: Error?) {
        lock.lock()
        closed = true
        if writesAtFirstClose == nil { writesAtFirstClose = chunks.count }
        let waiting = reads
        reads.removeAll()
        lock.unlock()
        for continuation in waiting { continuation.resume(throwing: NSError(domain: "fake", code: 3)) }
    }
    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }
    /// How many writes had been made when the flow was first closed; nil while it is open.
    var writesBeforeClose: Int? { lock.withLock { writesAtFirstClose } }
    /// Written bytes de-framed into DNS messages.
    var replies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        var buffer = DNSStreamFrameBuffer()
        var out: [Data] = []
        for chunk in chunks { out += (try? buffer.append(chunk)) ?? [] }
        return out
    }
}

final class DNSProxyFlowTests: XCTestCase {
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

    func testUDPQueriesAreAnsweredToTheirOwnPeersEvenWhenBatched() async throws {
        let engine = engine()
        let flow = FakeDatagramFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push([(DNS.query("one.example", id: 1), 100), (DNS.query("two.example", id: 2), 200)])
        let ok = await eventually { flow.writes.count == 2 }
        XCTAssertTrue(ok)
        let byPeer = Dictionary(uniqueKeysWithValues: flow.writes.map { ($0.1, DNS.id($0.0)) })
        XCTAssertEqual(byPeer, [100: 1, 200: 2])
        flow.fail()
        await engine.waitForFlows()
        XCTAssertTrue(flow.isClosed)
        XCTAssertEqual(engine.activeFlowCount, 0)
    }

    func testUDPTruncationThenTCPRetryDeliversFullAnswerAndRecordsOnce() async throws {
        let sink = RecordingSink()
        let upstream = ScriptedUpstream { query in
            let host = DNSNameFixture.firstQuestionName(query)
            return DNS.response(to: query, answers: (0..<50).map { DNS.a(host, UInt8($0)) })
        }
        let engine = engine(upstream, sink: sink)
        let udp = FakeDatagramFlow()
        let tcp = FakeStreamFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(udp, appAuditToken: token))
        let query = DNS.query("large.example", id: 0x0A0B)
        udp.push([(query, 1)])
        let gotUDP = await eventually { udp.writes.count == 1 }
        XCTAssertTrue(gotUDP)
        XCTAssertNotEqual(DNS.flags(udp.writes[0].0) & 0x0200, 0)
        XCTAssertEqual(sink.observations.count, 0)
        // The client now retries the same question over TCP, like a real stub resolver.
        XCTAssertTrue(engine.acceptStreamFlow(tcp, appAuditToken: token))
        tcp.push(try XCTUnwrap(DNSStreamFrameBuffer.encode(query)))
        let gotTCP = await eventually { tcp.replies.count == 1 }
        XCTAssertTrue(gotTCP)
        XCTAssertEqual(DNS.count(tcp.replies[0], at: 6), 50)
        XCTAssertEqual(DNS.flags(tcp.replies[0]) & 0x0200, 0)
        XCTAssertEqual(sink.observations.count, 1)
        await engine.stop()
    }

    func testUDPFlowClosesWhenIdleAndOpenFailureIsClean() async throws {
        let clock = ManualClock()
        let engine = engine(limits: DNSProxyLimits(idleTimeout: 0.15), clock: clock)
        let flow = FakeDatagramFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(flow, appAuditToken: token))
        await clock.waitForSleepers(1)
        clock.advance(by: 0.2)
        await engine.waitForFlows()
        XCTAssertTrue(flow.isClosed, "an idle flow must be closed by the proxy")
        let failing = FakeDatagramFlow()
        failing.openError = NSError(domain: "fake", code: 9)
        XCTAssertTrue(engine.acceptDatagramFlow(failing, appAuditToken: token))
        await engine.waitForFlows()
        XCTAssertTrue(failing.isClosed)
        XCTAssertEqual(engine.activeFlowCount, 0)
    }

    func testUDPOverloadDropsExcessQueriesInsteadOfGrowingWithoutBound() async throws {
        let gate = AsyncGate()
        let upstream = ScriptedUpstream { query in
            await gate.wait()
            return DNS.response(to: query, answers: [])
        }
        let engine = engine(upstream, limits: DNSProxyLimits(maximumQueriesInFlightPerFlow: 2, idleTimeout: 5))
        let flow = FakeDatagramFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push((1...5).map { (DNS.query("q\($0).example", id: UInt16($0)), $0) })
        let dropped = await eventually { engine.handler.statistics.snapshot.overloaded == 3 }
        XCTAssertTrue(dropped)
        await gate.open()
        let answered = await eventually { flow.writes.count == 2 }
        XCTAssertTrue(answered)
        await engine.stop()
    }

    // MARK: TCP

    func testTCPPipelinedQueriesSplitAcrossReadsAreAllAnswered() async throws {
        let engine = engine()
        let flow = FakeStreamFlow()
        XCTAssertTrue(engine.acceptStreamFlow(flow, appAuditToken: token))
        let stream =
            try XCTUnwrap(DNSStreamFrameBuffer.encode(DNS.query("a.example", id: 1))) + XCTUnwrap(DNSStreamFrameBuffer.encode(DNS.query("b.example", id: 2)))
        flow.push(stream.prefix(1))
        flow.push(stream.dropFirst(1).prefix(20))
        flow.push(stream.dropFirst(21))
        let both = await eventually { flow.replies.count == 2 }
        XCTAssertTrue(both)
        XCTAssertEqual(Set(flow.replies.map(DNS.id)), [1, 2])
        await engine.stop()
        XCTAssertTrue(flow.isClosed)
    }

    func testTCPMalformedFramingClosesTheFlowAndIsCounted() async throws {
        let engine = engine()
        let flow = FakeStreamFlow()
        XCTAssertTrue(engine.acceptStreamFlow(flow, appAuditToken: token))
        flow.push(Data([0, 3, 1, 2, 3]))
        await engine.waitForFlows()
        XCTAssertTrue(flow.isClosed)
        XCTAssertEqual(engine.handler.statistics.snapshot.malformedStreams, 1)
        XCTAssertTrue(flow.replies.isEmpty)
    }

    func testTCPClientHalfCloseStillGetsInFlightAnswers() async throws {
        let gate = AsyncGate()
        let upstream = ScriptedUpstream { query in
            await gate.wait()
            return DNS.response(to: query, answers: [DNS.a("late.example", 5)])
        }
        let engine = engine(upstream)
        let flow = FakeStreamFlow()
        XCTAssertTrue(engine.acceptStreamFlow(flow, appAuditToken: token))
        flow.push(try XCTUnwrap(DNSStreamFrameBuffer.encode(DNS.query("late.example", id: 7))))
        flow.endOfStream()
        await until("the query reaches the resolver") { upstream.received.count == 1 }
        XCTAssertFalse(flow.isClosed, "flow must stay open until the pending answer is written")
        await gate.open()
        await engine.waitForFlows()
        XCTAssertEqual(flow.replies.map(DNS.id), [7])
        XCTAssertTrue(flow.isClosed)
        XCTAssertEqual(flow.writesBeforeClose, 1, "the flow was closed only after the pending answer was written")
    }

    // MARK: lifecycle

    func testFlowLimitAndStopRejectNewFlowsSoTheSystemHandlesThem() async throws {
        let engine = engine(limits: DNSProxyLimits(maximumFlows: 2, idleTimeout: 5))
        let first = FakeDatagramFlow()
        let second = FakeStreamFlow()
        let third = FakeDatagramFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(first, appAuditToken: nil))
        XCTAssertTrue(engine.acceptStreamFlow(second, appAuditToken: nil))
        XCTAssertFalse(engine.acceptDatagramFlow(third, appAuditToken: nil))
        await engine.stop()
        XCTAssertTrue(first.isClosed)
        XCTAssertTrue(second.isClosed)
        XCTAssertEqual(engine.activeFlowCount, 0)
        XCTAssertFalse(engine.acceptDatagramFlow(FakeDatagramFlow(), appAuditToken: nil))
    }

    func testStopCancelsQueriesStuckInTheResolver() async throws {
        let clock = ManualClock()
        let upstream = ScriptedUpstream { _ in
            try await clock.sleep(for: 60)
            return Data()
        }
        let engine = engine(upstream, clock: clock)
        let flow = FakeDatagramFlow()
        XCTAssertTrue(engine.acceptDatagramFlow(flow, appAuditToken: token))
        flow.push([(DNS.query("stuck.example"), 1)])
        await clock.waitForSleepers(2)  // the flow's idle watch and the stuck query
        await engine.stop()  // returns only once the query has ended, so the clock was never moved
        XCTAssertTrue(flow.writes.isEmpty, "a cancelled query must not produce a late reply")
    }
}

actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter.resume() }
    }
}
