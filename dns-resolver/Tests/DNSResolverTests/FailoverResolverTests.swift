import Clocks
import Foundation
import PortsTestSupport
import Testing

@testable import DNSResolver

struct FailoverResolverTests {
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

    /// Both resolvers fail: what the caller is told.
    struct FailureCase: Sendable, CustomTestStringConvertible {
        let name: String
        let primary: ScriptedTransport.Behavior
        let secondary: ScriptedTransport.Behavior
        let expected: ResolverError
        var testDescription: String { name }
    }

    /// Pins invariants.md K22 with failover (BUG-RES-01): when every resolver fails, a failed authentication is reported as such,
    /// the primary's first; only when neither failed authentication is the result the combined `allResolversFailed`.
    @Test(
        "an authentication failure is not hidden by failover",
        arguments: [
            FailureCase(name: "primary pin, secondary unreachable", primary: .failWith(.pinMismatch), secondary: .fail, expected: .pinMismatch),
            FailureCase(name: "primary unreachable, secondary untrusted", primary: .fail, secondary: .failWith(.trustFailure), expected: .trustFailure),
            FailureCase(name: "both unreachable", primary: .fail, secondary: .fail, expected: .allResolversFailed),
            FailureCase(
                name: "both fail authentication", primary: .failWith(.pinMismatch), secondary: .failWith(.invalidCertificate), expected: .pinMismatch),
            FailureCase(
                name: "primary invalid answer, secondary unreachable", primary: .reply(milliseconds: 0, malformed: true), secondary: .fail,
                expected: .allResolversFailed)
        ])
    func authenticationFailureIsNotHiddenByFailover(row: FailureCase) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(["primary": row.primary, "secondary": row.secondary], clock: clock)
        let resolver = try FailoverResolver(transport: transport, secondaryDelay: 0.05, clock: clock)
        await #expect(throws: row.expected, "\(row.name): answered") {
            try await resolver.resolve(
                queryPacket(), primary: ResolverEndpoint(kind: .tls, host: "primary"), secondary: ResolverEndpoint(kind: .tls, host: "secondary"))
        }
    }

    @Test("a fast primary does not start the secondary")
    func fastPrimaryDoesNotStartSecondary() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 5, malformed: false), "secondary": .reply(milliseconds: 1, malformed: false)], clock: clock)
        let resolver = try FailoverResolver(transport: transport, secondaryDelay: 0.1, clock: clock)
        let task = resolve(resolver)
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the primary's reply
        clock.advance(by: 0.005)
        let result = try await task.value
        #expect(!result.usedSecondary)
        let calls = await transport.calls
        #expect(calls == ["primary"])
    }

    @Test("a slow primary races the secondary and the loser is cancelled")
    func slowPrimaryRacesSecondaryAndCancelsLoser() async throws {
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
        #expect(result.usedSecondary)
        let cancelled = await transport.cancellations
        #expect(cancelled == 1)
    }

    /// The secondary starts when the primary fails (so a 1 s delay is not waited out), and the failure is a mismatch or an error.
    @Test(
        "a primary that fails at once or answers for another query starts the secondary",
        arguments: [
            (ScriptedTransport.Behavior.fail, 1), (ScriptedTransport.Behavior.reply(milliseconds: 1, malformed: true), 2)
        ])
    func immediateFailureOrMismatchedResponseStartsSecondary(primaryBehavior: ScriptedTransport.Behavior, replies: Int) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(["primary": primaryBehavior, "secondary": .reply(milliseconds: 1, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 1, clock: clock), kind: .tcp)
        for _ in 0..<replies {
            await clock.waitForSleepers(3)  // the deadline, the secondary delay, and the reply now in flight
            clock.advance(by: 0.001)
        }
        let result = try await task.value
        #expect(result.usedSecondary)
    }

    @Test("a cancelled resolution does not start fresh queries")
    func cancellationDoesNotStartFreshQueries() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 500, malformed: false), "secondary": .reply(milliseconds: 500, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 0.2, clock: clock))
        await clock.waitForSleepers(3)  // the primary is waiting for its reply and nothing has moved the clock
        task.cancel()
        await #expect(throws: (any Error).self, "Cancellation ignored") { try await task.value }
        let calls = await transport.calls
        #expect(calls == ["primary"])
    }

    @Test("the overall deadline bounds the injected transport and starts no late secondary", arguments: [false, true])
    func overallDeadlineBoundsInjectedTransportAndDoesNotStartLateSecondary(hasSecondary: Bool) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 500, malformed: false), "secondary": .reply(milliseconds: 500, malformed: false)], clock: clock)
        let task = resolve(
            try FailoverResolver(transport: transport, secondaryDelay: 0.2, clock: clock), secondary: hasSecondary, timeout: 0.02)
        await clock.waitForSleepers(hasSecondary ? 3 : 2)  // the deadline, the secondary delay if any, the primary's reply
        clock.advance(by: 0.02)
        await #expect(throws: ResolverError.timeout, "Overall deadline ignored") { try await task.value }
        let calls = await transport.calls
        #expect(calls == ["primary"])
        let cancellations = await transport.cancellations
        #expect(cancellations == 1)
    }
}

extension FailoverResolverTests {
    /// Whoever intercepts the first server can keep the second one silent. The deadline must not turn the refusal into "timed out".
    @Test("a refused primary is still reported when the secondary never answers")
    func authenticationFailureOutlivesTheDeadline() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(["primary": .failWith(.pinMismatch), "secondary": .reply(milliseconds: 60_000, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 0.05, clock: clock), kind: .tls)
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the secondary's reply
        clock.advance(by: 5)
        await #expect(throws: ResolverError.pinMismatch) { try await task.value }
    }
}

/// A server that answers without having looked: a company's server for names outside, or a router whose own servers are out of reach.
extension FailoverResolverTests {
    /// Server failure, not implemented and refused, as RFC 1035 numbers them.
    static let refusals: [UInt8] = [2, 4, 5]

    @Test("a server that refuses to look a name up starts the secondary at once", arguments: refusals)
    func refusedLookupGoesToTheSecondary(code: UInt8) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .answer(code: code, milliseconds: 1), "secondary": .reply(milliseconds: 1, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 1, clock: clock))
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the primary's reply
        clock.advance(by: 0.001)
        // Without a secondary in flight only the two timers are left, and this ends with the primary's refusal.
        async let result = task.value
        await clock.waitForSleepers(3)
        clock.advance(by: 0.001)
        #expect(try await result.usedSecondary)
        #expect(clock.uptime() < 1)
    }

    @Test("a name that does not exist, and an answer without addresses, are answers", arguments: [UInt8(0), 3])
    func anAnswerEndsTheRace(code: UInt8) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .answer(code: code, milliseconds: 0), "secondary": .reply(milliseconds: 0, malformed: false)], clock: clock)
        let result = try await resolve(try FailoverResolver(transport: transport, secondaryDelay: 1, clock: clock)).value
        #expect(!result.usedSecondary)
        #expect(result.response[3] & 15 == code)
        #expect(await transport.calls == ["primary"])
    }

    @Test(
        "the refusal is the answer when no other server has a better one",
        arguments: [ScriptedTransport.Behavior.answer(code: 5, milliseconds: 0), .fail, .failWith(.pinMismatch)])
    func theRefusalIsKept(secondary: ScriptedTransport.Behavior) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(["primary": .answer(code: 2, milliseconds: 0), "secondary": secondary], clock: clock)
        let result = try await resolve(try FailoverResolver(transport: transport, secondaryDelay: 1, clock: clock)).value
        #expect(!result.usedSecondary)
        #expect(result.response[3] & 15 == 2)
    }

    @Test("the refusal is the answer when the other server stays silent until the deadline")
    func theRefusalOutlivesTheDeadline() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .answer(code: 5, milliseconds: 0), "secondary": .reply(milliseconds: 60_000, malformed: false)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 10, clock: clock))
        async let result = task.value
        await clock.waitForSleepers(3)  // the deadline, the secondary delay, the secondary's reply
        clock.advance(by: 5)
        #expect(try await result.response[3] & 15 == 5)
    }

    @Test("a refusal of the secondary does not end the wait for a slow primary")
    func refusalOfTheSecondaryWaitsForThePrimary() async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(
            ["primary": .reply(milliseconds: 300, malformed: false), "secondary": .answer(code: 5, milliseconds: 20)], clock: clock)
        let task = resolve(try FailoverResolver(transport: transport, secondaryDelay: 0.2, clock: clock))
        await clock.waitForSleepers(3)
        clock.advance(by: 0.2)
        await clock.waitForSleepers(3)
        clock.advance(by: 0.1)
        let result = try await task.value
        #expect(!result.usedSecondary)
        #expect(result.response[3] & 15 == 0)
    }

    @Test("a refusal of the only server reaches the program as it is", arguments: refusals)
    func refusalOfTheOnlyServer(code: UInt8) async throws {
        let clock = ManualClock()
        let transport = ScriptedTransport(["primary": .answer(code: code, milliseconds: 0)], clock: clock)
        let result = try await resolve(try FailoverResolver(transport: transport, clock: clock), secondary: false).value
        #expect(result.response[3] & 15 == code)
    }
}
