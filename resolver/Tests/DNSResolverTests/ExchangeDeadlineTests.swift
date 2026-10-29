import Clocks
import Darwin
import PortsTestSupport
import XCTest

@testable import DNSResolver

/// A UDP socket on the loopback address that is bound and never answers, so only a deadline or a cancel can end a query sent to it.
private final class SilentUDPPort: @unchecked Sendable {
    private let descriptor: Int32
    let port: UInt16
    init() throws {
        let handle = socket(AF_INET, SOCK_DGRAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(handle, $0, &length) }
        }
        guard bound == 0, named == 0 else {
            close(handle)
            throw ResolverError.invalidEndpoint
        }
        descriptor = handle
        port = UInt16(bigEndian: address.sin_port)
    }
    deinit { close(descriptor) }
}

/// A URL protocol that accepts every request and never answers it.
private final class SilentURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

/// SRP-RES-03: the deadline and the cancel of each of the three exchanges (Network.framework, URLSession, the DoH pool). A query ends
/// exactly once, with `timeout` when the clock passes its budget and with the task's cancellation when the task is cancelled.
final class ExchangeDeadlineTests: XCTestCase {
    private func udpEndpoint(_ port: UInt16) throws -> ResolverEndpoint { try ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port) }
    private func dohEndpoint() throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: "silent.invalid", url: URL(string: "https://silent.invalid/dns-query"))
    }
    private func silentSessions(clock: ManualClock) -> HTTPSDNSTransport {
        HTTPSDNSTransport(
            configurationForTesting: {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [SilentURLProtocol.self]
                return configuration
            }, clock: clock)
    }

    func testANetworkQueryEndsWithTimeoutWhenTheClockPassesItsBudget() async throws {
        let silent = try SilentUDPPort()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try udpEndpoint(silent.port)
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(2)  // the deadline and the retransmit timer, set once the first copy is sent
        clock.advance(by: 3)
        do {
            _ = try await query.value
            XCTFail("a silent server answered")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
        await until("the exchange to drop its timers") { clock.sleeperCount == 0 }
    }

    func testCancellingANetworkQueryEndsItWithCancellationAndStopsItsTimers() async throws {
        let silent = try SilentUDPPort()
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let endpoint = try udpEndpoint(silent.port)
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(2)
        query.cancel()
        do {
            _ = try await query.value
            XCTFail("a cancelled query answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await until("the exchange to drop its timers") { clock.sleeperCount == 0 }
    }

    func testAURLSessionQueryEndsWithTimeoutWhenTheClockPassesItsBudget() async throws {
        let clock = ManualClock()
        let transport = silentSessions(clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try dohEndpoint()
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(1)
        clock.advance(by: 3)
        do {
            _ = try await query.value
            XCTFail("a silent server answered")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
    }

    func testCancellingAURLSessionQueryEndsItWithCancellation() async throws {
        let clock = ManualClock()
        let transport = silentSessions(clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try dohEndpoint()
        let query = Task { try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 3) }
        await clock.waitForSleepers(1)
        query.cancel()
        do {
            _ = try await query.value
            XCTFail("a cancelled query answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await until("the deadline to be dropped") { clock.sleeperCount <= 1 }  // only the idle timer of the session may remain
    }
}
