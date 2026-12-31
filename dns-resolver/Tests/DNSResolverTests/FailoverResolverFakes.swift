import Clocks
import Foundation

@testable import DNSResolver

/// A transport whose answer for each host is scripted: it fails, fails with a given error, or replies after a time on the test's clock.
actor ScriptedTransport: DNSExchangeTransport {
    enum Behavior: Sendable {
        case reply(milliseconds: UInt64, malformed: Bool), fail, failWith(ResolverError)
        /// A valid reply that carries this response code.
        case answer(code: UInt8, milliseconds: UInt64)
    }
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
            case .answer(let code, let milliseconds):
                try await clock.sleep(for: TimeInterval(milliseconds) / 1000)
                var reply = queryPacket(id: UInt16(query[0]) << 8 | UInt16(query[1]), response: true)
                reply[3] |= code
                return reply
            }
        } catch is CancellationError {
            cancellations += 1
            throw CancellationError()
        }
    }
}
