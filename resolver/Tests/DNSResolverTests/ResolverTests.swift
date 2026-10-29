import Clocks
import PortsTestSupport
import XCTest
import Network
@testable import DNSResolver

func queryPacket(id: UInt16 = 0x1234, response: Bool = false, truncated: Bool = false) -> Data {
    Data([UInt8(id >> 8), UInt8(id & 255), response ? (truncated ? 0x83 : 0x81) : 0x01, response ? 0x80 : 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7])
        + Data("example".utf8) + Data([4]) + Data("test".utf8) + Data([0, 0, 1, 0, 1])
}
private actor ScriptedTransport: DNSExchangeTransport {
    enum Behavior: Sendable { case reply(milliseconds: UInt64, malformed: Bool), fail, failWith(ResolverError) }
    var calls: [String] = []
    var cancellations = 0
    let scripts: [String: Behavior]
    /// A reply takes its `milliseconds` on this clock, so a test releases it by moving the clock.
    let clock: any WallClock
    init(_ scripts: [String: Behavior], clock: any WallClock) {
        self.scripts = scripts
        self.clock = clock
    }
    func exchange(_ query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval) async throws -> Data {
        calls.append(endpoint.host)
        do {
            switch scripts[endpoint.host] ?? .fail {
            case .fail: throw ResolverError.transport("fixture")
            case .failWith(let error): throw error
            case .reply(let milliseconds, let malformed):
                try await clock.sleep(for: TimeInterval(milliseconds) / 1000)
                return queryPacket(id: malformed ? 7 : UInt16(query[0]) << 8 | UInt16(query[1]), response: true)
            }
        } catch is CancellationError {
            cancellations += 1
            throw CancellationError()
        }
    }
}

final class ResolverTests: XCTestCase, @unchecked Sendable {
    /// Starts a resolution on `clock`. Its sleepers are the overall deadline, the secondary delay (with a secondary) and each reply
    /// in flight, so a test waits for that many before it moves the clock.
    private func resolve(
        _ resolver: FailoverResolver, secondary: Bool = true, timeout: TimeInterval = 5, kind: ResolverProtocol = .udp
    ) -> Task<Resolution, Error> {
        Task {
            try await resolver.resolve(
                queryPacket(), primary: ResolverEndpoint(kind: kind, host: "primary"),
                secondary: secondary ? ResolverEndpoint(kind: kind, host: "secondary") : nil, timeout: timeout)
        }
    }
    func testEndpointAndQueryValidation() throws {
        XCTAssertThrowsError(try ResolverEndpoint(kind: .https, host: "resolver.test", url: URL(string: "http://resolver.test/dns-query")))
        XCTAssertThrowsError(try ResolverEndpoint(kind: .https, host: "resolver.test", url: URL(string: "https://user:secret@resolver.test/dns-query")))
        XCTAssertThrowsError(try ResolverEndpoint(kind: .tls, host: "bad\0host"))
        XCTAssertThrowsError(try DNSValidation.query(queryPacket(response: true)))
        var multi = queryPacket()
        multi[5] = 2
        XCTAssertThrowsError(try DNSValidation.query(multi))
        XCTAssertNoThrow(try DNSValidation.query(queryPacket()))
    }
    func testTransactionQuestionAndTruncationBinding() throws {
        let query = queryPacket()
        XCTAssertNoThrow(try DNSValidation.response(queryPacket(response: true), for: query))
        XCTAssertThrowsError(try DNSValidation.response(queryPacket(id: 9, response: true), for: query))
        var wrongQuestion = queryPacket(response: true)
        wrongQuestion[13] = 120
        XCTAssertThrowsError(try DNSValidation.response(wrongQuestion, for: query))
        XCTAssertThrowsError(try DNSValidation.response(queryPacket(response: true, truncated: true), for: query))
        XCTAssertTrue(try DNSValidation.response(queryPacket(response: true, truncated: true), for: query, permitTruncated: true).isTruncated)
    }
    func testStreamFrameFragmentsBoundsAndQUICFIN() throws {
        let message = queryPacket(response: true)
        let framed = try DNSFrameDecoder.encode(message)
        var decoder = DNSFrameDecoder()
        XCTAssertNil(try decoder.append(framed.prefix(1), complete: false))
        XCTAssertNil(try decoder.append(framed.dropFirst().dropLast(), complete: false))
        XCTAssertEqual(try decoder.append(framed.suffix(1), complete: false), message)
        var quic = DNSFrameDecoder()
        XCTAssertNil(try quic.append(framed, complete: false, requireFIN: true))
        XCTAssertEqual(try quic.append(Data(), complete: true, requireFIN: true), message)
        var extra = DNSFrameDecoder()
        XCTAssertThrowsError(try extra.append(framed + Data([0]), complete: true))
        var short = DNSFrameDecoder()
        XCTAssertThrowsError(try short.append(Data([0, 2, 0, 0]), complete: true))
        var incomplete = DNSFrameDecoder()
        XCTAssertThrowsError(try incomplete.append(framed.dropLast(), complete: true))
        XCTAssertThrowsError(try DNSFrameDecoder.encode(Data(repeating: 0, count: 65_536)))
    }
    /// Pins invariants.md K22 with failover (BUG-RES-01): when every resolver fails, a failed authentication is reported as such,
    /// the primary's first; only when neither failed authentication is the result the combined `allResolversFailed`.
    func testAnAuthenticationFailureIsNotHiddenByFailover() async throws {
        let cases: [(String, ScriptedTransport.Behavior, ScriptedTransport.Behavior, ResolverError)] = [
            ("primary pin, secondary unreachable", .failWith(.pinMismatch), .fail, .pinMismatch),
            ("primary unreachable, secondary untrusted", .fail, .failWith(.trustFailure), .trustFailure),
            ("both unreachable", .fail, .fail, .allResolversFailed),
            ("both fail authentication", .failWith(.pinMismatch), .failWith(.invalidCertificate), .pinMismatch),
            ("primary invalid answer, secondary unreachable", .reply(milliseconds: 0, malformed: true), .fail, .allResolversFailed)
        ]
        for (name, primary, secondary, expected) in cases {
            let clock = ManualClock()
            let transport = ScriptedTransport(["primary": primary, "secondary": secondary], clock: clock)
            let resolver = try FailoverResolver(transport: transport, secondaryDelay: 0.05, clock: clock)
            do {
                _ = try await resolver.resolve(
                    queryPacket(), primary: ResolverEndpoint(kind: .tls, host: "primary"), secondary: ResolverEndpoint(kind: .tls, host: "secondary"))
                XCTFail("\(name): answered")
            } catch { XCTAssertEqual(error as? ResolverError, expected, name) }
        }
    }
    func testFastPrimaryDoesNotStartSecondary() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 5, malformed: false), "secondary": .reply(milliseconds: 1, malformed: false)], clock: clock)
        let resolver = try FailoverResolver(transport: transport, secondaryDelay: 0.1, clock: clock)
        let task = resolve(resolver)
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the primary's reply
        clock.advance(by: 0.005)
        let result = try await task.value
        XCTAssertFalse(result.usedSecondary)
        let calls = await transport.calls
        XCTAssertEqual(calls, ["primary"])
    }
    func testSlowPrimaryRacesSecondaryAndCancelsLoser() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 500, malformed: false), "secondary": .reply(milliseconds: 5, malformed: false)], clock: clock)
        let resolver = try FailoverResolver(transport: transport, secondaryDelay: 0.02, clock: clock)
        let task = resolve(resolver)
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the primary's slow reply
        clock.advance(by: 0.02)
        await clock.waitForSleepers(3)  // the delay is over, so the secondary's reply is the third
        clock.advance(by: 0.005)
        let result = try await task.value
        XCTAssertTrue(result.usedSecondary)
        let cancelled = await transport.cancellations
        XCTAssertEqual(cancelled, 1)
    }
    func testImmediateFailureOrMismatchedResponseStartsSecondary() async throws {
        // The secondary starts when the primary fails (so a 1 s delay is not waited out), and the failure is a mismatch or an error.
        for (primaryBehavior, replies) in [(ScriptedTransport.Behavior.fail, 1), (.reply(milliseconds: 1, malformed: true), 2)] {
            let clock = ManualClock()
            let transport = ScriptedTransport(["primary": primaryBehavior, "secondary": .reply(milliseconds: 1, malformed: false)], clock: clock)
            let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 1, clock: clock), kind: .tcp)
            for _ in 0..<replies {
                await clock.waitForSleepers(3)  // the deadline, the secondary delay, and the reply now in flight
                clock.advance(by: 0.001)
            }
            let result = try await task.value
            XCTAssertTrue(result.usedSecondary)
        }
    }
    func testCancellationDoesNotStartFreshQueries() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 500, malformed: false), "secondary": .reply(milliseconds: 500, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 0.2, clock: clock))
        await clock.waitForSleepers(3)  // the primary is waiting for its reply and nothing has moved the clock
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation ignored")
        } catch {}
        let calls = await transport.calls
        XCTAssertEqual(calls, ["primary"])
    }
    func testOverallDeadlineBoundsInjectedTransportAndDoesNotStartLateSecondary() async throws {
        for hasSecondary in [false, true] {
            let clock = ManualClock()
            let transport = ScriptedTransport(
                ["primary": .reply(milliseconds: 500, malformed: false), "secondary": .reply(milliseconds: 500, malformed: false)], clock: clock)
            let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 0.2, clock: clock), secondary: hasSecondary, timeout: 0.02)
            await clock.waitForSleepers(hasSecondary ? 3 : 2)  // the deadline, the secondary delay if any, the primary's reply
            clock.advance(by: 0.02)
            do {
                _ = try await task.value
                XCTFail("Overall deadline ignored")
            } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
            let calls = await transport.calls
            XCTAssertEqual(calls, ["primary"])
            let cancellations = await transport.cancellations
            XCTAssertEqual(cancellations, 1)
        }
    }

}
