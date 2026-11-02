import Clocks
import Foundation
import Network
import PortsTestSupport
import Security
import Testing

@testable import DNSResolver

/// Synthetic test PKI from Fixtures/ (see its README). The root is trusted only through the internal test anchors of
/// the transport under test; nothing is installed in any keychain or trust store.
enum TestPKI {
    static func data(_ name: String, _ ext: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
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
            try Test.cancel("PKCS12 fixture could not be imported (\(status))")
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

/// The ways a test builds a transport that production does not: against test trust anchors, over a scripted URLSession configuration
/// or over a scripted network.
extension HTTPSDNSTransport {
    /// `bootstrapProtocols`: ALPN identifiers offered on the bootstrap path, most preferred first. HTTP/2 is preferred; HTTP/1.1 is the
    /// RFC 8484 baseline for servers that do not negotiate `h2`.
    init(
        testTrustAnchors: [Data], testVerifyDate: Date? = nil, bootstrapProtocols: [String] = ["h2", "http/1.1"],
        idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()
    ) {
        let verification = TLSVerificationContext(testAnchorsDER: testTrustAnchors, testVerifyDate: testVerifyDate)
        self.init(
            verification: verification,
            pool: DoHConnectionPool(
                factory: NWDoHLinkFactory(verification: verification, applicationProtocols: bootstrapProtocols), idleTimeout: idleTimeout, clock: clock),
            sessions: DoHSessionCache(configurationFactory: { .ephemeral }, verification: verification, idleTimeout: idleTimeout, clock: clock))
    }
    init(
        configurationForTesting: @escaping @Sendable () -> URLSessionConfiguration, idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout,
        clock: any WallClock = SystemClock()
    ) {
        let verification = TLSVerificationContext()
        self.init(
            verification: verification, pool: Self.sharedPool,
            sessions: DoHSessionCache(configurationFactory: configurationForTesting, verification: verification, idleTimeout: idleTimeout, clock: clock))
    }
    /// Bootstrap path over a scripted network instead of sockets.
    init(linkFactory: any DoHLinkFactory, idleTimeout: TimeInterval = DoHConnectionPool.defaultIdleTimeout, clock: any WallClock = SystemClock()) {
        self.init(
            verification: TLSVerificationContext(), pool: DoHConnectionPool(factory: linkFactory, idleTimeout: idleTimeout, clock: clock),
            sessions: Self.sharedSessions)
    }
    /// Closes every pooled connection and session now (they otherwise close when idle).
    var openConnectionCount: Int { pool.connectionCount }
    var openSessionCount: Int { sessions.sessionCount }
    func closeConnections() {
        pool.closeAll()
        sessions.closeAll()
    }
}
