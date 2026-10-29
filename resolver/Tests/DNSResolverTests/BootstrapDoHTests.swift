import Clocks
import PortsTestSupport
import XCTest
import Network
import Security
@testable import DNSResolver

/// Synthetic test PKI from Fixtures/ (see its README). The root is trusted only through the internal test anchors of
/// the transport under test; nothing is installed in any keychain or trust store.
enum TestPKI {
    static func data(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
    /// Inside the leaf's 397-day validity window (issued 27 October 2026).
    static let verifyDate = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
    static func rootDER() throws -> Data { try data("test-root", "der") }
    static func leafSPKIHash() throws -> Data { try data("test-leaf-spki", "sha256") }
    static func identity() throws -> SecIdentity {
        var items: CFArray?
        let status = SecPKCS12Import(
            try data("test-identity", "p12") as CFData,
            [kSecImportExportPassphrase as String: "synthetic-test-only", kSecImportToMemoryOnly as String: true] as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first, let identity = first[kSecImportItemIdentity as String] else {
            throw XCTSkip("PKCS12 fixture could not be imported (\(status))")
        }
        return identity as! SecIdentity
    }
}

struct ObservedRequest: Sendable {
    var serverName: String?
    var applicationProtocol: String?
    /// HTTP/2 pseudo-headers and fields, or the HTTP/1.1 request line under ":request-line" plus lower-cased fields.
    var headers: [String: String] = [:]
    var body = Data()
}
enum ServerReply: Sendable {
    /// A DNS message with the right content type.
    case dns(Data, huffman: Bool)
    case http(status: Int, contentType: String?, body: Data)
    /// Accept the request and never answer.
    case silence
}

/// A real TLS server on loopback that records the SNI, the negotiated ALPN and the request it receives. HTTP/2 is
/// parsed with the production frame buffer and HPACK decoder; the response encoding is written independently here.
final class LocalDoHServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.openconnection.doh.test-server")
    private let listener: NWListener
    private let respond: @Sendable (ObservedRequest) -> ServerReply
    private let lock = NSLock()
    private var connections: [ServerConnection] = []
    private var seen: [ObservedRequest] = []
    private var handshakes: [(name: String?, proto: String?)] = []
    fileprivate let chunkedHTTP1: Bool
    /// HTTP/1.1 replies keep the connection open and several requests may follow on it (default: answer once, then close).
    fileprivate let keepAliveHTTP1: Bool
    private(set) var port: UInt16 = 0

    init(
        identity: SecIdentity, alpn: [String], chunkedHTTP1: Bool = false, keepAliveHTTP1: Bool = false,
        respond: @escaping @Sendable (ObservedRequest) -> ServerReply
    ) throws {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, sec_identity_create(identity)!)
        for proto in alpn { proto.withCString { sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, $0) } }
        let parameters = NWParameters(tls: tls)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        self.respond = respond
        self.chunkedHTTP1 = chunkedHTTP1
        self.keepAliveHTTP1 = keepAliveHTTP1
    }
    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let served = ServerConnection(connection, server: self, queue: self.queue)
            self.lock.lock()
            self.connections.append(served)
            self.lock.unlock()
            served.start()
        }
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        listener.cancel()
        lock.lock()
        let all = connections
        connections = []
        lock.unlock()
        all.forEach { $0.cancel() }
    }
    var requests: [ObservedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
    var handshakeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return handshakes.count
    }
    fileprivate func record(handshake name: String?, proto: String?) {
        lock.lock()
        handshakes.append((name, proto))
        lock.unlock()
    }
    fileprivate func record(_ request: ObservedRequest) -> ServerReply {
        lock.lock()
        seen.append(request)
        lock.unlock()
        return respond(request)
    }

    private final class ServerConnection: @unchecked Sendable {
        let connection: NWConnection
        unowned let server: LocalDoHServer
        let queue: DispatchQueue
        var request = ObservedRequest()
        /// HTTP/2: the request being assembled on each stream.
        var streamRequests: [UInt32: ObservedRequest] = [:]
        var http2 = false
        var preface = [UInt8]()
        var frames = HTTP2FrameBuffer()
        var decoder = HPACKDecoder()
        var text = [UInt8]()
        init(_ connection: NWConnection, server: LocalDoHServer, queue: DispatchQueue) {
            self.connection = connection
            self.server = server
            self.queue = queue
        }
        func cancel() { connection.cancel() }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in if case .ready = state { self?.ready() } }
            connection.start(queue: queue)
        }
        func ready() {
            let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata
            request.serverName = metadata.flatMap { sec_protocol_metadata_get_server_name($0.securityProtocolMetadata) }.map { String(cString: $0) }
            request.applicationProtocol = metadata.flatMap { sec_protocol_metadata_get_negotiated_protocol($0.securityProtocolMetadata) }.map {
                String(cString: $0)
            }
            server.record(handshake: request.serverName, proto: request.applicationProtocol)
            http2 = request.applicationProtocol == "h2"
            if http2 { send(HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded()) }
            receive()
        }
        func send(_ bytes: [UInt8], final: Bool = false) {
            connection.send(
                content: Data(bytes), contentContext: final ? .finalMessage : .defaultMessage, isComplete: final, completion: .contentProcessed { _ in })
        }
        func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
                guard let self, error == nil else { return }
                if let data, !data.isEmpty { if self.http2 { self.consumeHTTP2(Array(data)) } else { self.consumeHTTP1(Array(data)) } }
                if !complete { self.receive() }
            }
        }

        // HTTP/2 side
        func consumeHTTP2(_ incoming: [UInt8]) {
            var rest = incoming[...]
            if preface.count < 24 {
                let take = min(24 - preface.count, rest.count)
                preface += rest.prefix(take)
                rest = rest.dropFirst(take)
                if preface.count == 24 {
                    guard preface == HTTP2DoHSession.connectionPreface else {
                        connection.cancel()
                        return
                    }
                }
            }
            frames.append(Data(rest))
            while let frame = try? frames.next() {
                switch frame.type {
                case HTTP2Frame.settings where frame.flags & HTTP2Frame.ack == 0:
                    send(HTTP2Frame(type: HTTP2Frame.settings, flags: HTTP2Frame.ack, stream: 0, payload: []).encoded())
                case HTTP2Frame.headers:
                    guard let headers = try? decoder.decode(frame.payload) else {
                        connection.cancel()
                        return
                    }
                    var assembled = streamRequests[frame.stream] ?? request
                    for header in headers { assembled.headers[header.name] = header.value }
                    streamRequests[frame.stream] = assembled
                case HTTP2Frame.data:
                    streamRequests[frame.stream, default: request].body.append(contentsOf: frame.payload)
                    if frame.flags & HTTP2Frame.endStream != 0 { answerHTTP2(stream: frame.stream) }
                default: break
                }
            }
        }
        func answerHTTP2(stream: UInt32) {
            guard let observed = streamRequests.removeValue(forKey: stream) else { return }
            switch server.record(observed) {
            case .silence: return
            case .dns(let body, let huffman):
                send(
                    headersFrame(stream: stream, status: "200", contentType: "application/dns-message", length: body.count, huffman: huffman)
                        + HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: stream, payload: Array(body)).encoded())
            case .http(let status, let contentType, let body):
                send(
                    headersFrame(stream: stream, status: String(status), contentType: contentType, length: body.count, huffman: false, endStream: body.isEmpty)
                        + (body.isEmpty ? [] : HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: stream, payload: Array(body)).encoded()))
            }
        }
        func headersFrame(stream: UInt32, status: String, contentType: String?, length: Int, huffman: Bool, endStream: Bool = false) -> [UInt8] {
            func value(_ text: String) -> [UInt8] {
                huffman
                    ? HPACKEncoder.integer(HPACKHuffman.encode(Array(text.utf8)).count, prefix: 7, flags: 0x80) + HPACKHuffman.encode(Array(text.utf8))
                    : HPACKEncoder.string(text)
            }
            var block = HPACKEncoder.integer(8, prefix: 4, flags: 0) + value(status)
            if let contentType { block += HPACKEncoder.integer(31, prefix: 4, flags: 0) + value(contentType) }
            block += HPACKEncoder.integer(28, prefix: 4, flags: 0) + value(String(length))
            return HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders | (endStream ? HTTP2Frame.endStream : 0), stream: stream, payload: block)
                .encoded()
        }

        // HTTP/1.1 side
        func consumeHTTP1(_ incoming: [UInt8]) {
            text += incoming
            while consumeOneHTTP1Request() {}
        }
        func consumeOneHTTP1Request() -> Bool {
            guard let end = (0..<max(0, text.count - 3)).first(where: { text[$0] == 13 && text[$0 + 1] == 10 && text[$0 + 2] == 13 && text[$0 + 3] == 10 })
            else { return false }
            let lines = String(decoding: text[0..<end], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [":request-line": lines[0]]
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            guard text.count >= end + 4 + length else { return false }
            request.headers = headers
            request.body = Data(text[(end + 4)..<(end + 4 + length)])
            text.removeFirst(end + 4 + length)
            let reply = server.record(request)
            switch reply {
            case .silence: break
            case .dns(let body, _): answerHTTP1(status: 200, contentType: "application/dns-message", body: body)
            case .http(let status, let contentType, let body): answerHTTP1(status: status, contentType: contentType, body: body)
            }
            return server.keepAliveHTTP1 && !text.isEmpty
        }
        func answerHTTP1(status: Int, contentType: String?, body: Data) {
            var head = "HTTP/1.1 \(status) Status\r\n"
            if let contentType { head += "Content-Type: \(contentType)\r\n" }
            var payload: [UInt8]
            if server.chunkedHTTP1 {
                head += "Transfer-Encoding: chunked\r\n"
                let half = body.count / 2
                payload =
                    Array("\(String(half, radix: 16))\r\n".utf8) + body.prefix(half) + Array("\r\n\(String(body.count - half, radix: 16))\r\n".utf8)
                    + body.dropFirst(half) + Array("\r\n0\r\n\r\n".utf8)
            } else {
                head += "Content-Length: \(body.count)\r\n"
                payload = Array(body)
            }
            if server.keepAliveHTTP1 {
                head += "\r\n"
                send(Array(head.utf8) + payload)
            } else {
                head += "Connection: close\r\n\r\n"
                send(Array(head.utf8) + payload, final: true)
            }
        }
    }
}

final class BootstrapDoHTests: XCTestCase, @unchecked Sendable {
    private let dohName = "resolver.test"
    private func query() -> Data { queryPacket(id: 0x5151) }
    private func answer(_ request: ObservedRequest, huffman: Bool = false) -> ServerReply {
        .dns(queryPacket(id: UInt16(request.body[0]) << 8 | UInt16(request.body[1]), response: true), huffman: huffman)
    }
    private func endpoint(port: UInt16, host: String? = nil, bootstrap: String? = "127.0.0.1", pin: Data? = nil) throws -> ResolverEndpoint {
        let host = host ?? dohName
        return try ResolverEndpoint(
            kind: .https, host: host, port: port, url: URL(string: "https://\(host):\(port)/dns-query"), spkiSHA256: pin, bootstrapAddress: bootstrap)
    }
    private func server(alpn: [String] = ["h2", "http/1.1"], chunked: Bool = false, _ respond: (@Sendable (ObservedRequest) -> ServerReply)? = nil) async throws
        -> LocalDoHServer
    {
        let fixture = self
        let server = try LocalDoHServer(identity: try TestPKI.identity(), alpn: alpn, chunkedHTTP1: chunked, respond: respond ?? { fixture.answer($0) })
        try await server.start()
        return server
    }
    private func transport(protocols: [String] = ["h2", "http/1.1"], clock: any WallClock = SystemClock()) throws -> HTTPSDNSTransport {
        HTTPSDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, bootstrapProtocols: protocols, clock: clock)
    }

    // MARK: Name authenticated at a numeric address

    func testHTTP2NameIsAuthenticatedWhileConnectingToLoopbackAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        // `resolver.test` has no DNS record anywhere, so success also proves that no name resolution was needed.
        let endpoint = try endpoint(port: server.port)
        let evidence = try await transport().exchangeWithEvidence(query(), endpoint: endpoint, timeout: 5)
        XCTAssertEqual(evidence.response, queryPacket(id: 0x5151, response: true), "app-facing transaction ID is restored")
        XCTAssertEqual(evidence.attempts.first?.query.prefix(2), Data([0, 0]), "wire ID is zero (RFC 8484)")
        let seen = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(seen.serverName, dohName, "SNI is the URL's host, not the address")
        XCTAssertEqual(seen.applicationProtocol, "h2")
        XCTAssertEqual(seen.headers[":authority"], "\(dohName):\(server.port)")
        XCTAssertEqual(seen.headers[":method"], "POST")
        XCTAssertEqual(seen.headers[":scheme"], "https")
        XCTAssertEqual(seen.headers[":path"], "/dns-query")
        XCTAssertEqual(seen.headers["content-type"], "application/dns-message")
        XCTAssertEqual(seen.headers["accept"], "application/dns-message")
        XCTAssertEqual(seen.headers["content-length"], String(query().count))
        XCTAssertEqual(seen.body.prefix(2), Data([0, 0]))
        XCTAssertEqual(seen.body.dropFirst(2), query().dropFirst(2))
    }

    func testHuffmanCodedHTTP2ResponseHeadersAreDecoded() async throws {
        let server = try await server { [self] in answer($0, huffman: true) }
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        XCTAssertEqual(response, queryPacket(id: 0x5151, response: true))
    }

    func testHTTP11IsUsedWhenTheServerOffersNoHTTP2() async throws {
        let server = try await server(alpn: ["http/1.1"])
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        XCTAssertEqual(response, queryPacket(id: 0x5151, response: true))
        let seen = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(seen.applicationProtocol, "http/1.1")
        XCTAssertEqual(seen.serverName, dohName)
        XCTAssertEqual(seen.headers[":request-line"], "POST /dns-query HTTP/1.1")
        XCTAssertEqual(seen.headers["host"], "\(dohName):\(server.port)")
    }

    func testHTTP11IsUsedWhenTheServerIgnoresALPNAndAnswersChunked() async throws {
        let server = try await server(alpn: [], chunked: true)
        defer { server.stop() }
        let response = try await transport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        XCTAssertEqual(response, queryPacket(id: 0x5151, response: true))
        XCTAssertNil(try XCTUnwrap(server.requests.first).applicationProtocol)
    }

    func testClientCanBeRestrictedToHTTP11() async throws {
        let server = try await server()
        defer { server.stop() }
        _ = try await transport(protocols: ["http/1.1"]).exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
        XCTAssertEqual(server.requests.first?.applicationProtocol, "http/1.1")
    }

    func testHTTPLevelErrorsOverBothProtocols() async throws {
        for alpn in [["h2"], ["http/1.1"]] {
            let label = alpn[0]
            let server = try await server(alpn: alpn) { request in
                switch request.body.count {
                default: return .http(status: 503, contentType: "text/plain", body: Data("busy".utf8))
                }
            }
            defer { server.stop() }
            let endpoint = try endpoint(port: server.port)
            do {
                _ = try await transport().exchange(query(), endpoint: endpoint, timeout: 5)
                XCTFail("503 accepted over \(label)")
            } catch { XCTAssertEqual(error as? ResolverError, .httpStatus(503), label) }
        }
        let redirect = try await server { _ in .http(status: 302, contentType: nil, body: Data()) }
        defer { redirect.stop() }
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: redirect.port), timeout: 5)
            XCTFail("redirect followed")
        } catch { XCTAssertEqual(error as? ResolverError, .redirectDenied) }
        let wrongType = try await server { _ in .http(status: 200, contentType: "text/html", body: Data("<html>".utf8)) }
        defer { wrongType.stop() }
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: wrongType.port), timeout: 5)
            XCTFail("wrong media type accepted")
        } catch { XCTAssertEqual(error as? ResolverError, .contentType) }
        let mismatched = try await server { _ in .dns(queryPacket(id: 0x7777, response: true), huffman: false) }
        defer { mismatched.stop() }
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: mismatched.port), timeout: 5)
            XCTFail("response for another transaction accepted")
        } catch { XCTAssertEqual(error as? ResolverError, .responseMismatch) }
    }

    // MARK: Authentication failures

    func testCertificateForAnotherNameIsRejectedEvenAtTheSameAddress() async throws {
        let server = try await server()
        defer { server.stop() }
        // The fixture certificate covers resolver.test, localhost and loopback IPs, not other.test.
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: server.port, host: "other.test"), timeout: 5)
            XCTFail("accepted a certificate that does not cover the name")
        } catch { XCTAssertEqual(error as? ResolverError, .invalidCertificate) }
        XCTAssertTrue(server.requests.isEmpty, "no DNS bytes were sent over the unauthenticated connection")
    }

    func testCertificateOutsideTheTrustStoreIsRejected() async throws {
        let server = try await server()
        defer { server.stop() }
        do {
            _ = try await HTTPSDNSTransport().exchange(query(), endpoint: try endpoint(port: server.port), timeout: 5)
            XCTFail("accepted an untrusted root")
        } catch { XCTAssertEqual(error as? ResolverError, .trustFailure) }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testSPKIPinIsEnforcedOnTheBootstrapPath() async throws {
        let server = try await server()
        defer { server.stop() }
        let good = try await transport().exchange(query(), endpoint: try endpoint(port: server.port, pin: try TestPKI.leafSPKIHash()), timeout: 5)
        XCTAssertEqual(good, queryPacket(id: 0x5151, response: true))
        let before = server.requests.count
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: server.port, pin: Data(repeating: 0x42, count: 32)), timeout: 5)
            XCTFail("wrong pin accepted")
        } catch { XCTAssertEqual(error as? ResolverError, .pinMismatch) }
        XCTAssertEqual(server.requests.count, before, "a pin mismatch sends nothing")
    }

    // MARK: Failure handling

    func testSilentServerHitsTheDeadlineAndCancellationIsPrompt() async throws {
        let server = try await server { _ in .silence }
        defer { server.stop() }
        let endpoint = try endpoint(port: server.port)
        let clock = ManualClock()
        let first = Task { try await self.transport(clock: clock).exchange(self.query(), endpoint: endpoint, timeout: 0.6) }
        await until("the silent server to receive the query") { server.requests.count == 1 }
        clock.advance(by: 0.6)
        do {
            _ = try await first.value
            XCTFail("answered")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
        // The clock never reaches this query's 30 s deadline, so only the cancellation can end it, and promptly.
        let ended = Ended()
        let task = Task {
            defer { ended.set() }
            return try await self.transport(clock: clock).exchange(self.query(), endpoint: endpoint, timeout: 30)
        }
        await until("the second query to reach the server") { server.requests.count == 2 }
        task.cancel()
        await until("the cancelled query to end", limit: 2) { ended.isSet }
        do {
            _ = try await task.value
            XCTFail("answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    }

    func testNothingListeningFailsWithoutWaitingForTheDeadline() async throws {
        let server = try await server()
        let port = server.port
        server.stop()
        try await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        do {
            _ = try await transport().exchange(query(), endpoint: try endpoint(port: port), timeout: 10)
            XCTFail("connected to nothing")
        } catch { guard case ResolverError.transport = error else { return XCTFail("unexpected \(error)") } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    // MARK: Endpoint rules

    func testBootstrapAddressValidation() throws {
        let url = URL(string: "https://resolver.test/dns-query")!
        XCTAssertNoThrow(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "192.0.2.7"))
        XCTAssertNoThrow(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "2001:db8::7"))
        XCTAssertThrowsError(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "bootstrap.example"), "a bootstrap must be numeric")
        XCTAssertThrowsError(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: ""))
        XCTAssertThrowsError(
            try ResolverEndpoint(kind: .https, host: "192.0.2.1", url: URL(string: "https://192.0.2.1/dns-query")!, bootstrapAddress: "192.0.2.7"),
            "a numeric URL host needs no bootstrap")
        XCTAssertThrowsError(
            try ResolverEndpoint(kind: .tls, host: "192.0.2.1", serverName: dohName, bootstrapAddress: "192.0.2.7"),
            "DoT carries the address as its host instead")
        XCTAssertEqual(try ResolverEndpoint(kind: .https, host: dohName, url: url).bootstrapAddress, nil)
        let decoded = try JSONDecoder().decode(
            ResolverEndpoint.self, from: JSONEncoder().encode(try ResolverEndpoint(kind: .https, host: dohName, url: url, bootstrapAddress: "192.0.2.7")))
        XCTAssertEqual(decoded.bootstrapAddress, "192.0.2.7")
    }
}

/// Interoperability against Node's independent HTTP/2 and HTTP/1.1 implementation (not our server code), run as a child
/// process on loopback. Skipped when `node` is not installed.
final class BootstrapDoHInteropTests: XCTestCase, @unchecked Sendable {
    private func nodeURL() -> URL? {
        for path in ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"] where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
    private func startNode() throws -> (Process, UInt16, FileHandle) {
        guard let node = nodeURL() else { throw XCTSkip("node is not installed") }
        let fixtures = try XCTUnwrap(Bundle.module.url(forResource: "interop-doh-server", withExtension: "js", subdirectory: "Fixtures"))
            .deletingLastPathComponent()
        let process = Process()
        process.executableURL = node
        process.arguments = [
            fixtures.appendingPathComponent("interop-doh-server.js").path, fixtures.appendingPathComponent("test-leaf-key.pem").path,
            fixtures.appendingPathComponent("test-leaf.pem").path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        var text = ""
        let deadline = Date().addingTimeInterval(10)
        while !text.contains("\n"), Date() < deadline {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }  // the child closed its output without announcing a port
            text += String(decoding: chunk, as: UTF8.self)
        }
        guard text.hasPrefix("READY "), let port = UInt16(text.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            process.terminate()
            throw XCTSkip("node server did not start: \(text)")
        }
        return (process, port, pipe.fileHandleForReading)
    }
    /// The request records the child prints, one JSON line each; reads until `count` lines have arrived.
    private func seenRequests(_ handle: FileHandle, count: Int) -> [[String: Any]] {
        var text = ""
        while text.split(separator: "\n").count < count {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            text += String(decoding: chunk, as: UTF8.self)
        }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    func testClientInteroperatesWithNodeOverHTTP2AndHTTP11() async throws {
        let (process, port, output) = try startNode()
        defer { process.terminate() }
        let url = URL(string: "https://resolver.test:\(port)/dns-query")!
        let endpoint = try ResolverEndpoint(kind: .https, host: "resolver.test", port: port, url: url, bootstrapAddress: "127.0.0.1")
        let query = queryPacket(id: 0x3141)
        for protocols in [["h2", "http/1.1"], ["http/1.1"]] {
            let transport = HTTPSDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, bootstrapProtocols: protocols)
            let response = try await transport.exchange(query, endpoint: endpoint, timeout: 5)
            XCTAssertEqual(response, queryPacket(id: 0x3141, response: true), "\(protocols)")
        }
        let seen = seenRequests(output, count: 2)
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(seen.first?["httpVersion"] as? String, "2.0")
        XCTAssertEqual(seen.first?["alpn"] as? String, "h2")
        XCTAssertEqual(seen.last?["httpVersion"] as? String, "1.1")
        XCTAssertEqual(seen.last?["alpn"] as? String, "http/1.1")
        for request in seen {
            XCTAssertEqual(request["sni"] as? String, "resolver.test")
            XCTAssertEqual(request["method"] as? String, "POST")
            XCTAssertEqual(request["authority"] as? String, "resolver.test:\(port)")
            XCTAssertEqual(request["path"] as? String, "/dns-query")
            XCTAssertEqual(request["contentType"] as? String, "application/dns-message")
            XCTAssertEqual(request["bodyLength"] as? Int, query.count)
        }
    }
}
