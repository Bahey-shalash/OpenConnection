import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DNSResolver

/// The DoH transport on its bootstrap path against a real TLS server on loopback (`LocalDoHServer`, in
/// `HTTPSDNSTransportFakes.swift`). It is an integration suite because it imports a PKCS#12 identity and runs the system trust
/// evaluation (real Security). Topics: this file is the name authenticated at a numeric address and the failure handling,
/// `+Authentication` the typed authentication failures, `+Reuse` the handshakes counted on real sockets and `+NodeInterop` Node.
@Suite(.tags(.integration))
struct HTTPSDNSTransportIntegrationTests {
    let dohName = "resolver.test"

    func query() -> Data { queryPacket(id: 0x5151) }
    static func answer(_ request: ObservedRequest, huffman: Bool = false) -> ServerReply {
        .dns(queryPacket(id: UInt16(request.body[0]) << 8 | UInt16(request.body[1]), response: true), huffman: huffman)
    }
    func endpoint(port: UInt16, host: String? = nil, bootstrap: String? = "127.0.0.1", pin: Data? = nil) throws -> ResolverEndpoint {
        let host = host ?? dohName
        return try ResolverEndpoint(
            kind: .https, host: host, port: port, url: URL(string: "https://\(host):\(port)/dns-query"), spkiSHA256: pin, bootstrapAddress: bootstrap)
    }
    func server(
        alpn: [String] = ["h2", "http/1.1"], chunked: Bool = false, keepAlive: Bool = false, _ respond: (@Sendable (ObservedRequest) -> ServerReply)? = nil
    ) async throws -> LocalDoHServer {
        let server = try LocalDoHServer(
            identity: try TestPKI.identity(), alpn: alpn, chunkedHTTP1: chunked, keepAliveHTTP1: keepAlive,
            respond: respond ?? { Self.answer($0) })
        try await server.start()
        return server
    }
    func transport(protocols: [String] = ["h2", "http/1.1"], idle: TimeInterval = 30, clock: any WallClock = SystemClock()) throws -> HTTPSDNSTransport {
        HTTPSDNSTransport(
            testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, bootstrapProtocols: protocols, idleTimeout: idle, clock: clock)
    }

    // MARK: Name authenticated at a numeric address

    @Test("HTTP/2 authenticates the name while connecting to a loopback address")
    func http2NameIsAuthenticatedWhileConnectingToLoopbackAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        // `resolver.test` has no DNS record anywhere, so success also proves that no name resolution was needed.
        let endpoint = try endpoint(port: server.port)
        let evidence = try await transport().exchangeWithEvidence(query(), endpoint: endpoint, timeout: 5)
        #expect(evidence.response == queryPacket(id: 0x5151, response: true), "app-facing transaction ID is restored")
        #expect(evidence.attempts.first?.query.prefix(2) == Data([0, 0]), "wire ID is zero (RFC 8484)")
        let seen = try #require(server.requests.first)
        #expect(seen.serverName == dohName, "SNI is the URL's host, not the address")
        #expect(seen.applicationProtocol == "h2")
        #expect(seen.headers[":authority"] == "\(dohName):\(server.port)")
        #expect(seen.headers[":method"] == "POST")
        #expect(seen.headers[":scheme"] == "https")
        #expect(seen.headers[":path"] == "/dns-query")
        #expect(seen.headers["content-type"] == "application/dns-message")
        #expect(seen.headers["accept"] == "application/dns-message")
        #expect(seen.headers["content-length"] == String(query().count))
        #expect(seen.body.prefix(2) == Data([0, 0]))
        #expect(seen.body.dropFirst(2) == query().dropFirst(2))
    }

    @Test("Huffman-coded HTTP/2 response headers are decoded")
    func huffmanCodedHTTP2ResponseHeadersAreDecoded() async throws {
        let server = try await server { Self.answer($0, huffman: true) }
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        #expect(response == queryPacket(id: 0x5151, response: true))
    }

    @Test("HTTP/1.1 is used when the server offers no HTTP/2")
    func http11IsUsedWhenTheServerOffersNoHTTP2() async throws {
        let server = try await server(alpn: ["http/1.1"])
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        #expect(response == queryPacket(id: 0x5151, response: true))
        let seen = try #require(server.requests.first)
        #expect(seen.applicationProtocol == "http/1.1")
        #expect(seen.serverName == dohName)
        #expect(seen.headers[":request-line"] == "POST /dns-query HTTP/1.1")
        #expect(seen.headers["host"] == "\(dohName):\(server.port)")
    }

    @Test("HTTP/1.1 is used when the server ignores ALPN and answers in chunks")
    func http11IsUsedWhenTheServerIgnoresALPNAndAnswersChunked() async throws {
        let server = try await server(alpn: [], chunked: true)
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        #expect(response == queryPacket(id: 0x5151, response: true))
        #expect(try #require(server.requests.first).applicationProtocol == nil)
    }

    @Test("the client can be restricted to HTTP/1.1")
    func clientCanBeRestrictedToHTTP11() async throws {
        let server = try await server()
        defer { server.stop() }
        _ = try await transport(protocols: ["http/1.1"]).exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        #expect(server.requests.first?.applicationProtocol == "http/1.1")
    }

    @Test("an HTTP 503 is reported as a status error over HTTP/2 and HTTP/1.1", arguments: ["h2", "http/1.1"])
    func http503IsReportedAsAStatusError(protocolName: String) async throws {
        let server = try await server(alpn: [protocolName]) { _ in .http(status: 503, contentType: "text/plain", body: Data("busy".utf8)) }
        defer { server.stop() }
        let endpoint = try endpoint(port: server.port)
        let transport = try transport()
        await #expect(throws: ResolverError.httpStatus(503), "503 accepted over \(protocolName)") {
            try await transport.exchange(query(), endpoint: endpoint, timeout: 5)
        }
    }

    @Test("a redirect is not followed")
    func redirectIsNotFollowed() async throws {
        let redirect = try await server { _ in .http(status: 302, contentType: nil, body: Data()) }
        defer { redirect.stop() }
        let endpoint = try endpoint(port: redirect.port)
        let transport = try transport()
        await #expect(throws: ResolverError.redirectDenied, "redirect followed") { try await transport.exchange(query(), endpoint: endpoint, timeout: 5) }
    }

    @Test("a reply with the wrong media type is refused")
    func wrongMediaTypeIsRefused() async throws {
        let wrongType = try await server { _ in .http(status: 200, contentType: "text/html", body: Data("<html>".utf8)) }
        defer { wrongType.stop() }
        let endpoint = try endpoint(port: wrongType.port)
        let transport = try transport()
        await #expect(throws: ResolverError.contentType, "wrong media type accepted") { try await transport.exchange(query(), endpoint: endpoint, timeout: 5) }
    }

    @Test("a response for another transaction is refused")
    func responseForAnotherTransactionIsRefused() async throws {
        let mismatched = try await server { _ in .dns(queryPacket(id: 0x7777, response: true), huffman: false) }
        defer { mismatched.stop() }
        let endpoint = try endpoint(port: mismatched.port)
        let transport = try transport()
        await #expect(throws: ResolverError.responseMismatch, "response for another transaction accepted") {
            try await transport.exchange(query(), endpoint: endpoint, timeout: 5)
        }
    }

    // MARK: Failure handling

    @Test("a silent server hits the deadline and a cancellation is prompt")
    func silentServerHitsTheDeadlineAndCancellationIsPrompt() async throws {
        let server = try await server { _ in .silence }
        defer { server.stop() }
        let endpoint = try endpoint(port: server.port)
        let clock = ManualClock()
        let first = Task { try await self.transport(clock: clock).exchange(self.query(), endpoint: endpoint, timeout: 0.6) }
        await until("the silent server to receive the query") { server.requests.count == 1 }
        clock.advance(by: 0.6)
        await #expect(throws: ResolverError.timeout, "answered") { try await first.value }
        // The clock never reaches this query's 30 s deadline, so only the cancellation can end it, and promptly.
        let ended = LockedBox(false)
        let task = Task {
            defer { ended.value = true }
            return try await self.transport(clock: clock).exchange(self.query(), endpoint: endpoint, timeout: 30)
        }
        await until("the second query to reach the server") { server.requests.count == 2 }
        task.cancel()
        await until("the cancelled query to end", limit: 2) { ended.value }
        await #expect(throws: CancellationError.self, "answered") { try await task.value }
    }

    @Test("nothing listening fails without waiting for the deadline")
    func nothingListeningFailsWithoutWaitingForTheDeadline() async throws {
        let server = try await server()
        let port = server.port
        server.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        let transport = try transport()
        let endpoint = try endpoint(port: port)
        let failure = await #expect(throws: ResolverError.self, "connected to nothing") {
            try await transport.exchange(query(), endpoint: endpoint, timeout: 10)
        }
        guard case .transport? = failure else {
            Issue.record("unexpected \(String(describing: failure))")
            return
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
