import Clocks
import PortsTestSupport
import XCTest
import Network
@testable import DNSResolver

private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        do {
            guard let handler else { throw ResolverError.transport("Missing fixture") }
            let (response, body) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func install(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }
}

private final class LoopbackFixture: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.openconnection.dns.test-server")
    let tcp: NWListener
    var udp: NWListener?
    var connections: [NWConnection] = []
    var receivedUDP = 0, receivedTCP = 0
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        tcp = try NWListener(using: parameters)
    }
    /// Plain UDP server that ignores the first copy of each query and answers the next, like a lossy NAT resolver.
    var dropFirstUDP = false
    /// Plain UDP server that sends a datagram that is not the answer (another transaction ID) before the real answer.
    var strayFirstUDP = false
    func start(udpTruncation: Bool = false, lossyUDP: Bool = false, strayUDP: Bool = false) async throws -> UInt16 {
        tcp.newConnectionHandler = { [weak self] connection in self?.serveTCP(connection) }
        let port = try await ready(tcp)
        dropFirstUDP = lossyUDP
        strayFirstUDP = strayUDP
        if udpTruncation || lossyUDP || strayUDP {
            let parameters = NWParameters.udp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
            let listener = try NWListener(using: parameters)
            udp = listener
            listener.newConnectionHandler = { [weak self] connection in self?.serveUDP(connection) }
            _ = try await ready(listener)
        }
        return port
    }
    func ready(_ listener: NWListener) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port {
                        continuation.resume(returning: port.rawValue)
                    } else {
                        continuation.resume(throwing: ResolverError.invalidEndpoint)
                    }
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func serveTCP(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        var decoder = DNSFrameDecoder()
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, complete, error in
                guard let self, error == nil else {
                    connection.cancel()
                    return
                }
                do {
                    if let query = try decoder.append(data ?? Data(), complete: complete) {
                        self.receivedTCP += 1
                        var response = query
                        response[2] = 0x81
                        response[3] = 0x80
                        let framed = try DNSFrameDecoder.encode(response)
                        connection.send(
                            content: framed.prefix(1),
                            completion: .contentProcessed { _ in
                                self.queue.asyncAfter(deadline: .now() + 0.005) {
                                    connection.send(content: framed.dropFirst(), completion: .contentProcessed { _ in })
                                }
                            })
                    } else if !complete {
                        receive()
                    }
                } catch { connection.cancel() }
            }
        }
        receive()
    }
    func serveUDP(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        func receive() {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self, let data, error == nil else { return }
                self.receivedUDP += 1
                if self.dropFirstUDP && self.receivedUDP == 1 {
                    receive()
                    return
                }
                var response = data
                response[2] = self.dropFirstUDP || self.strayFirstUDP ? 0x81 : 0x83
                response[3] = 0x80
                if self.strayFirstUDP {
                    var stray = response
                    stray[0] ^= 0xff
                    connection.send(content: stray, completion: .contentProcessed { _ in })
                }
                connection.send(content: response, completion: .contentProcessed { _ in })
            }
        }
        receive()
    }
    func counts() -> (Int, Int) { queue.sync { (receivedUDP, receivedTCP) } }
    func stop() {
        queue.sync {
            tcp.cancel()
            udp?.cancel()
            for connection in connections { connection.cancel() }
            connections.removeAll()
        }
    }
}

final class TransportTests: XCTestCase, @unchecked Sendable {
    func dohTransport() -> HTTPSDNSTransport {
        HTTPSDNSTransport(configurationForTesting: {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureURLProtocol.self]
            return config
        })
    }
    func endpoint() throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: "fixture.invalid", url: URL(string: "https://fixture.invalid/dns-query"))
    }
    func testDoHPostEncodingZeroIDAndResponseRestoration() async throws {
        FixtureURLProtocol.install { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/dns-message")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/dns-message")
            let wire: Data
            if let body = request.httpBody {
                wire = body
            } else {
                let stream = try XCTUnwrap(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var result = Data()
                var buffer = [UInt8](repeating: 0, count: 1024)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw ResolverError.invalidQuery }
                    if count == 0 { break }
                    result.append(contentsOf: buffer.prefix(count))
                    guard result.count <= 65_535 else { throw ResolverError.oversizedMessage }
                }
                wire = result
            }
            XCTAssertEqual(wire.prefix(2), Data([0, 0]))
            var response = wire
            response[2] = 0x81
            response[3] = 0x80
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2", headerFields: ["Content-Type": "application/dns-message"])!, response
            )
        }
        let result = try await dohTransport().exchangeWithEvidence(queryPacket(), endpoint: endpoint(), timeout: 1)
        XCTAssertEqual(result.response, queryPacket(response: true))
        XCTAssertEqual(result.attempts.first?.query.prefix(2), Data([0, 0]))
        XCTAssertEqual(result.attempts.first?.response.prefix(2), Data([0, 0]))
    }
    func testDoHRejectsMediaStatusAndOversizedBodies() async throws {
        for variant in 0..<3 {
            FixtureURLProtocol.install { request in
                let status = variant == 0 ? 503 : 200
                let media = variant == 1 ? "text/html" : "application/dns-message"
                let body = variant == 2 ? Data(repeating: 0, count: 65_536) : queryPacket(id: 0, response: true)
                return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: ["Content-Type": media])!, body)
            }
            do {
                _ = try await dohTransport().exchange(queryPacket(), endpoint: endpoint(), timeout: 1)
                XCTFail("Invalid DoH response accepted")
            } catch {}
        }
    }
    func testRealLoopbackTCPWithSplitLengthPrefix() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start()
        let response = try await NetworkDNSTransport().exchange(
            (Data([0, 0]) + queryPacket()).dropFirst(2), endpoint: ResolverEndpoint(kind: .tcp, host: "127.0.0.1", port: port), timeout: 1)
        XCTAssertEqual(response, queryPacket(response: true))
        XCTAssertEqual(fixture.counts().1, 1)
    }
    func testRealLoopbackUDPTruncationFallsBackToTCP() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(udpTruncation: true)
        let response = try await NetworkDNSTransport().exchangeWithEvidence(
            queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 1)
        XCTAssertEqual(response.response, queryPacket(response: true))
        XCTAssertEqual(response.attempts.map(\.endpoint.kind), [.udp, .tcp])
        let counts = fixture.counts()
        XCTAssertEqual(counts.0, 1)
        XCTAssertEqual(counts.1, 1)
    }
    func testALostUDPQueryIsSentAgainWithinTheDeadline() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(lossyUDP: true)
        let clock = ManualClock()
        let transport = NetworkDNSTransport(clock: clock)
        let exchange = Task {
            try await transport.exchangeWithEvidence(
                queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 3)
        }
        await clock.waitForSleepers(2)  // the 3 s deadline and the retransmit timer, set once the first copy is sent
        await until("the server to receive and drop the first copy") { fixture.counts().0 == 1 }
        clock.advance(by: 1)  // the retransmit interval
        let response = try await exchange.value
        XCTAssertEqual(response.response, queryPacket(response: true))
        XCTAssertEqual(response.attempts.map(\.endpoint.kind), [.udp], "answered over UDP, no TCP fallback")
        XCTAssertEqual(fixture.counts().0, 2)
    }
    /// Pins BUG-RES-02: a datagram that does not answer the query (here another transaction ID) is dropped, and the real answer
    /// that follows is taken, over UDP and without a TCP fallback.
    func testAStrayUDPDatagramIsIgnoredAndTheRealAnswerIsTaken() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(strayUDP: true)
        let response = try await NetworkDNSTransport().exchangeWithEvidence(
            queryPacket(), endpoint: ResolverEndpoint(kind: .udp, host: "127.0.0.1", port: port), timeout: 2)
        XCTAssertEqual(response.response, queryPacket(response: true))
        XCTAssertEqual(response.attempts.map(\.endpoint.kind), [.udp])
        XCTAssertEqual(fixture.counts().0, 1, "answered by the first copy of the query, not a retransmit")
    }
    func testTLSDoesNotDowngradeToPlaintextDNS() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start()
        do {
            _ = try await NetworkDNSTransport().exchange(
                queryPacket(), endpoint: ResolverEndpoint(kind: .tls, host: "127.0.0.1", port: port, serverName: "fixture.invalid"), timeout: 0.1)
            XCTFail("Plaintext server accepted as TLS")
        } catch {}
        XCTAssertEqual(fixture.counts().1, 0)
    }
    func testQUICUsesEncryptedTransportAndHonorsDeadlineAgainstPlainUDPEndpoint() async throws {
        let fixture = try LoopbackFixture()
        defer { fixture.stop() }
        let port = try await fixture.start(udpTruncation: true)
        let start = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await NetworkDNSTransport().exchange(
                queryPacket(), endpoint: ResolverEndpoint(kind: .quic, host: "127.0.0.1", port: port, serverName: "fixture.invalid"), timeout: 0.1)
            XCTFail("Plain UDP endpoint accepted as DoQ")
        } catch {}
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
        XCTAssertLessThan(elapsed, 1)
        XCTAssertEqual(fixture.counts().1, 0)
    }

}
