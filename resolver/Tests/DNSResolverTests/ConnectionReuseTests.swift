import Clocks
import PortsTestSupport
import XCTest
import Network
@testable import DNSResolver

// Connection reuse for DoH. Three layers: the sans-I/O HTTP/2 connection and HTTP/1.1 keep-alive, the pool over a scripted
// network that counts the connections it is asked for, the URLSession path (sessions counted the same way), and a few
// cases over real TLS sockets on loopback (LocalDoHServer in BootstrapDoHTests.swift) that count handshakes.

/// `XCTAssertEqual` whose first operand may be asynchronous.
private func assertEqual<T: Equatable>(
    _ expression: @autoclosure () async throws -> T, _ expected: @autoclosure () -> T, _ message: String = "", file: StaticString = #filePath,
    line: UInt = #line
) async rethrows {
    let value = try await expression()
    XCTAssertEqual(value, expected(), message, file: file, line: line)
}

// MARK: Sans-I/O HTTP/2 connection

final class HTTP2ConnectionTests: XCTestCase {
    private let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test/dns-query")!)
    private let body = queryPacket(id: 0, response: true)
    private func settings(_ entries: [(UInt16, UInt32)] = [], ack: Bool = false) -> [UInt8] {
        let payload = entries.flatMap {
            [UInt8($0.0 >> 8), UInt8($0.0 & 255), UInt8($0.1 >> 24), UInt8($0.1 >> 16 & 255), UInt8($0.1 >> 8 & 255), UInt8($0.1 & 255)]
        }
        return HTTP2Frame(type: HTTP2Frame.settings, flags: ack ? HTTP2Frame.ack : 0, stream: 0, payload: payload).encoded()
    }
    private func response(_ stream: UInt32, block: [UInt8]? = nil, body: Data? = nil) -> [UInt8] {
        let payload = body ?? self.body
        let headers =
            block
            ?? (HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
                + HPACKEncoder.literal(nameIndex: 28, value: String(payload.count)))
        return HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: stream, payload: headers).encoded()
            + HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: stream, payload: Array(payload)).encoded()
    }
    /// Frames a client wrote, with the preface stripped when `preface` is set.
    private func frames(_ data: Data, preface: Bool = false) -> [HTTP2Frame] {
        var buffer = HTTP2FrameBuffer()
        buffer.append(preface ? data.dropFirst(24) : data)
        var result: [HTTP2Frame] = []
        while let frame = try! buffer.next() { result.append(frame) }
        return result
    }
    private func streamsOpened(_ data: Data) -> [UInt32] { frames(data).filter { $0.type == HTTP2Frame.headers }.map(\.stream) }
    private func connection() -> HTTP2DoHConnection { HTTP2DoHConnection(target: target) }

    func testStreamsAreOddAndIncreasingAndAnswersMayArriveOutOfOrder() throws {
        var connection = connection()
        _ = connection.begin()
        var out = Data()
        for tag in 0..<3 { out += try connection.submit(tag: tag, query: queryPacket(id: 0)).output }
        XCTAssertEqual(streamsOpened(out), [1, 3, 5], "all three are in flight at once, before the server's SETTINGS")
        XCTAssertEqual(connection.outstanding, 3)
        // Answers: stream 5 first, then 1, then 3.
        let progress = try connection.receive(Data(settings() + response(5) + response(1) + response(3)), endOfStream: false)
        XCTAssertEqual(progress.completed.map(\.tag), [2, 0, 1])
        for outcome in progress.completed { XCTAssertEqual(try outcome.result.get(), body) }
        XCTAssertTrue(connection.isIdle)
    }

    func testReceivedDataIsCreditedBackToTheServerOnTheConnection() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.submit(tag: 0, query: queryPacket(id: 0))
        let progress = try connection.receive(Data(settings() + response(1)), endOfStream: false)
        let updates = frames(progress.output).filter { $0.type == HTTP2Frame.windowUpdate }
        XCTAssertEqual(updates.map(\.stream), [0], "the stream ended with that frame, so only the connection window needs a credit")
        XCTAssertEqual(updates.first?.payload, [0, 0, 0, UInt8(body.count)])
    }

    func testServerConcurrencyLimitQueuesExchangesUntilAStreamFinishes() throws {
        var connection = connection()
        _ = connection.begin()
        var out = Data()
        _ = try connection.receive(Data(settings([(3, 2)])), endOfStream: false)
        for tag in 0..<5 { out += try connection.submit(tag: tag, query: queryPacket(id: 0)).output }
        XCTAssertEqual(streamsOpened(out), [1, 3], "only two streams may be open")
        XCTAssertEqual(connection.unsentTags, [2, 3, 4])
        let next = try connection.receive(Data(response(1)), endOfStream: false)
        XCTAssertEqual(next.completed.map(\.tag), [0])
        XCTAssertEqual(streamsOpened(next.output), [5], "a finished stream frees a slot at once")
        XCTAssertEqual(connection.unsentTags, [3, 4])
    }

    func testConnectionSendWindowBlocksUntilWindowUpdate() throws {
        var connection = connection()
        _ = connection.begin()
        let big = Data(repeating: 1, count: 16_384)  // the default connection window (65535) fits three of these
        var out = Data()
        for tag in 0..<5 { out += try connection.submit(tag: tag, query: big).output }
        XCTAssertEqual(streamsOpened(out).count, 3)
        XCTAssertEqual(connection.unsentTags, [3, 4])
        let update = HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: 0, payload: [0, 0, 0x80, 0]).encoded()  // +32768
        let progress = try connection.receive(Data(settings() + update), endOfStream: false)
        XCTAssertEqual(streamsOpened(progress.output), [7, 9])
        XCTAssertTrue(connection.unsentTags.isEmpty)
    }

    func testGoAwayFailsOnlyUnprocessedStreamsAndLetsTheRestFinish() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<3 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }  // streams 1, 3, 5
        let goAway = HTTP2Frame(type: HTTP2Frame.goAway, flags: 0, stream: 0, payload: [0, 0, 0, 3, 0, 0, 0, 0]).encoded()
        var progress = try connection.receive(Data(settings() + goAway), endOfStream: false)
        XCTAssertEqual(progress.completed.map(\.tag), [2])
        XCTAssertTrue(progress.completed[0].unprocessed, "stream 5 is above the last-stream ID")
        XCTAssertTrue(connection.isDraining)
        let late = try connection.submit(tag: 9, query: queryPacket(id: 0))
        XCTAssertTrue(late.output.isEmpty && late.completed.isEmpty)
        XCTAssertEqual(connection.unsentTags, [9], "nothing new is started on a draining connection (the pool never offers one)")
        progress = try connection.receive(Data(response(1) + response(3)), endOfStream: false)
        XCTAssertEqual(progress.completed.map(\.tag), [0, 1])
        XCTAssertEqual(try progress.completed[0].result.get(), body)
    }

    func testGoAwayWithErrorAndRefusedStreamAreMarkedForRetry() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }
        var progress = try connection.receive(
            Data(settings() + HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: 3, payload: [0, 0, 0, 7]).encoded()), endOfStream: false)
        XCTAssertEqual(progress.completed.map(\.tag), [1])
        XCTAssertTrue(progress.completed[0].unprocessed, "REFUSED_STREAM was never processed")
        progress = try connection.receive(
            Data(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: 1, payload: [0, 0, 0, 2]).encoded()), endOfStream: false)
        XCTAssertFalse(progress.completed[0].unprocessed, "INTERNAL_ERROR may have been processed")
        guard case .failure(let error) = progress.completed[0].result, case ResolverError.transport = error else {
            return XCTFail("a reset is a transport failure")
        }
    }

    func testClosingTheConnectionFailsEverythingOutstanding() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.receive(Data(settings([(3, 1)])), endOfStream: false)
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }
        let progress = try connection.receive(Data(), endOfStream: true)
        XCTAssertEqual(Set(progress.completed.map(\.tag)), [0, 1])
        XCTAssertEqual(progress.completed.first { $0.tag == 1 }?.unprocessed, true, "never written")
        XCTAssertTrue(connection.isIdle)
    }

    func testCancelResetsTheStreamAndALateAnswerIsIgnoredButKeepsHeaderCompressionInSync() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }  // streams 1 and 3
        let cancel = connection.cancel(tag: 0)
        let reset = try XCTUnwrap(frames(cancel.output).first)
        XCTAssertEqual(reset.type, HTTP2Frame.resetStream)
        XCTAssertEqual(reset.stream, 1)
        // The late answer for stream 1 inserts "x-seen: 1" into the HPACK dynamic table (index 62); the answer for stream 3
        // refers to it. If the abandoned block were skipped, decoding stream 3 would fail.
        let late = response(
            1,
            block: HPACKEncoder.literal(nameIndex: 8, value: "200") + [0x40] + HPACKEncoder.string("x-seen") + HPACKEncoder.string("1")
                + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message"))
        let live = response(
            3, block: HPACKEncoder.literal(nameIndex: 8, value: "200") + [0x80 | 62] + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message"))
        let progress = try connection.receive(Data(settings() + late + live), endOfStream: false)
        XCTAssertEqual(progress.completed.map(\.tag), [1])
        XCTAssertEqual(try progress.completed[0].result.get(), body)
        XCTAssertFalse(frames(progress.output).contains { $0.type == HTTP2Frame.windowUpdate && $0.stream == 1 }, "no credit for a stream we reset")
    }

    func testFramesOnAStreamThatWasNeverOpenedAreProtocolErrors() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.submit(tag: 0, query: queryPacket(id: 0))
        XCTAssertThrowsError(try connection.receive(Data(settings() + response(5)), endOfStream: false))
        var other = self.connection()
        _ = other.begin()
        _ = try other.submit(tag: 0, query: queryPacket(id: 0))
        XCTAssertThrowsError(try other.receive(Data(settings() + response(2)), endOfStream: false), "server-initiated stream IDs are even")
    }
}

// MARK: HTTP/1.1 keep-alive

final class HTTP1KeepAliveTests: XCTestCase {
    private let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test/dns-query")!)
    private let body = queryPacket(id: 0, response: true)
    private func head(_ extra: String = "", version: String = "HTTP/1.1") -> Data {
        Data("\(version) 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: \(body.count)\r\n\(extra)\r\n".utf8)
    }
    private func run(_ response: Data, endOfStream: Bool = false) throws -> DoHSessionProgress {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0), keepAlive: true)
        _ = try session.begin()
        return try session.receive(response, endOfStream: endOfStream)
    }

    func testKeepAliveRequestDoesNotAskForClose() throws {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0), keepAlive: true)
        XCTAssertFalse(String(decoding: try session.begin(), as: UTF8.self).lowercased().contains("connection:"))
        var oneShot = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        XCTAssertTrue(String(decoding: try oneShot.begin(), as: UTF8.self).contains("Connection: close\r\n"))
    }
    func testConnectionIsReusableOnlyWhenTheResponseIsSelfDelimitedAndNotClosing() throws {
        XCTAssertTrue(try run(head() + body).connectionReusable)
        XCTAssertTrue(try run(head("Connection: keep-alive\r\n") + body).connectionReusable)
        XCTAssertFalse(try run(head("Connection: close\r\n") + body).connectionReusable)
        XCTAssertFalse(try run(head("connection: Upgrade, Close\r\n") + body).connectionReusable)
        XCTAssertFalse(try run(head(version: "HTTP/1.0") + body).connectionReusable, "HTTP/1.0 is not relied on for persistence")
        XCTAssertFalse(try run(head() + body + Data("extra".utf8)).connectionReusable, "bytes after the response")
        XCTAssertFalse(try run(head() + body, endOfStream: true).connectionReusable, "the server hung up with its answer")
        let chunked =
            Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nTransfer-Encoding: chunked\r\n\r\n\(String(body.count, radix: 16))\r\n".utf8)
            + body + Data("\r\n0\r\n\r\n".utf8)
        XCTAssertTrue(try run(chunked).connectionReusable)
        let untilClose = try run(Data("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n\r\n".utf8) + body, endOfStream: true)
        XCTAssertEqual(untilClose.response, body)
        XCTAssertFalse(untilClose.connectionReusable)
    }
}

// MARK: Scripted network for the pool

/// A resolver reachable only through `DoHLinkFactory`: counts the connections it is asked for and plays the server side
/// of HTTP/2 (parsed with the production frame buffer and HPACK decoder) or HTTP/1.1 on each of them.
final class ScriptedNetwork: DoHLinkFactory, @unchecked Sendable {
    enum Reaction: Sendable { case answer, answerAfter(TimeInterval), silence, closeConnection, goAway(lastStream: UInt32), refuseStream }
    struct Seen: Sendable {
        let link: Int
        let stream: UInt32?
        let head: String
        let query: Data
    }
    let applicationProtocol: String?
    /// The server's time: an `answerAfter` reply is released by moving this clock, apart from the client's own timers.
    let serverClock = ManualClock()
    /// Decides what the server does with request number `n` (counted from 1) on connection `link` (counted from 0).
    var react: @Sendable (_ link: Int, _ n: Int) -> Reaction = { _, _ in .answer }
    /// HTTP/1.1: answer with `Connection: close` and hang up.
    var closeAfterAnswer = false
    var failToConnect = false
    var refuseLinks = false
    private let lock = NSLock()
    private var all: [ScriptedLink] = [], seenRequests: [Seen] = [], resets: [UInt32] = [], openNow = 0, openMax = 0
    init(applicationProtocol: String?) { self.applicationProtocol = applicationProtocol }

    func makeLink(endpoint: ResolverEndpoint, bootstrapAddress: String) throws -> any DoHLink {
        if refuseLinks { throw ResolverError.invalidEndpoint }
        lock.lock()
        defer { lock.unlock() }
        let link = ScriptedLink(network: self, index: all.count)
        all.append(link)
        return link
    }
    var linkCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return all.count
    }
    var links: [ScriptedLink] {
        lock.lock()
        defer { lock.unlock() }
        return all
    }
    var seen: [Seen] {
        lock.lock()
        defer { lock.unlock() }
        return seenRequests
    }
    var resetStreams: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return resets
    }
    /// Most requests the server had received and not yet answered at one moment.
    var maximumInFlight: Int {
        lock.lock()
        defer { lock.unlock() }
        return openMax
    }
    fileprivate func record(_ request: Seen) {
        lock.lock()
        seenRequests.append(request)
        openNow += 1
        openMax = max(openMax, openNow)
        lock.unlock()
    }
    fileprivate func answered() {
        lock.lock()
        openNow -= 1
        lock.unlock()
    }
    fileprivate func recordReset(_ stream: UInt32) {
        lock.lock()
        resets.append(stream)
        lock.unlock()
    }
}

final class ScriptedLink: DoHLink, @unchecked Sendable {
    private unowned let network: ScriptedNetwork
    let index: Int
    private let lock = NSLock()
    private var queue: DispatchQueue?
    private var handler: (@Sendable (DoHLinkEvent) -> Void)?
    private var closed = false, hungUp = false
    // Server side state, touched only on the pool queue.
    private var http2 = false, preface = [UInt8](), frames = HTTP2FrameBuffer(), decoder = HPACKDecoder(), text = [UInt8]()
    private var pending: [UInt32: (headers: [String: String], body: Data)] = [:]
    private var requestNumber = 0

    init(network: ScriptedNetwork, index: Int) {
        self.network = network
        self.index = index
    }
    var closedByClient: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func start(queue: DispatchQueue, handler: @escaping @Sendable (DoHLinkEvent) -> Void) {
        lock.lock()
        self.queue = queue
        self.handler = handler
        lock.unlock()
        if network.failToConnect {
            queue.async { handler(.failed(ResolverError.transport("scripted: connection refused"))) }
            return
        }
        http2 = network.applicationProtocol == "h2"
        queue.async { handler(.ready(applicationProtocol: self.network.applicationProtocol)) }
        if http2 { deliver(HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded(), after: 0) }
    }
    func send(_ data: Data, completion: @escaping @Sendable (Error?) -> Void) {
        lock.lock()
        let queue = self.queue
        lock.unlock()
        feed(Array(data))
        queue?.async { completion(nil) }
    }
    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    /// The server closes the connection (as seen by the client: end of stream).
    func serverHangsUp() {
        lock.lock()
        let queue = self.queue
        let handler = self.handler
        lock.unlock()
        queue?.async { [self] in
            guard !hungUp, !closedByClient else { return }
            hungUp = true
            handler?(.data(Data(), endOfStream: true))
        }
    }
    private func deliver(_ bytes: [UInt8], after delay: TimeInterval) {
        lock.lock()
        let queue = self.queue
        let handler = self.handler
        lock.unlock()
        after(delay, on: queue) { [self] in
            guard !hungUp, !closedByClient else { return }
            handler?(.data(Data(bytes), endOfStream: false))
        }
    }
    /// Runs `work` on `queue` once the server clock has moved `delay`; at once (in order with other work) when there is no delay.
    private func after(_ delay: TimeInterval, on queue: DispatchQueue?, _ work: @escaping @Sendable () -> Void) {
        guard let queue else { return }
        if delay > 0 { _ = ClockTimer(after: delay, clock: network.serverClock, queue: queue, work) } else { queue.async(execute: work) }
    }

    private func feed(_ incoming: [UInt8]) {
        if !http2 {
            text += incoming
            while consumeHTTP1() {}
            return
        }
        var rest = incoming[...]
        if preface.count < 24 {
            let take = min(24 - preface.count, rest.count)
            preface += rest.prefix(take)
            rest = rest.dropFirst(take)
        }
        frames.append(Data(rest))
        while let frame = try? frames.next() {
            switch frame.type {
            case HTTP2Frame.headers:
                var headers: [String: String] = [:]
                for header in (try? decoder.decode(frame.payload)) ?? [] { headers[header.name] = header.value }
                pending[frame.stream] = (headers, Data())
            case HTTP2Frame.data:
                pending[frame.stream]?.body.append(contentsOf: frame.payload)
                if frame.flags & HTTP2Frame.endStream != 0, let request = pending.removeValue(forKey: frame.stream) {
                    handle(
                        stream: frame.stream, head: request.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"),
                        query: request.body)
                }
            case HTTP2Frame.resetStream: network.recordReset(frame.stream)
            default: break
            }
        }
    }
    private func consumeHTTP1() -> Bool {
        guard let end = (0..<max(0, text.count - 3)).first(where: { text[$0] == 13 && text[$0 + 1] == 10 && text[$0 + 2] == 13 && text[$0 + 3] == 10 }) else {
            return false
        }
        let head = String(decoding: text[0..<end], as: UTF8.self)
        let length =
            head.components(separatedBy: "\r\n").compactMap { line -> Int? in
                line.lowercased().hasPrefix("content-length:") ? Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) : nil
            }.first ?? 0
        guard text.count >= end + 4 + length else { return false }
        let query = Data(text[(end + 4)..<(end + 4 + length)])
        text.removeFirst(end + 4 + length)
        handle(stream: nil, head: head, query: query)
        return !text.isEmpty
    }

    private func handle(stream: UInt32?, head: String, query: Data) {
        requestNumber += 1
        network.record(ScriptedNetwork.Seen(link: index, stream: stream, head: head, query: query))
        let answerBody = queryPacket(id: UInt16(query[0]) << 8 | UInt16(query[1]), response: true)
        switch network.react(index, requestNumber) {
        case .answer: respond(stream, answerBody, after: 0)
        case .answerAfter(let delay): respond(stream, answerBody, after: delay)
        case .silence: break
        case .closeConnection:
            network.answered()
            serverHangsUp()
        case .goAway(let last):
            network.answered()
            deliver(HTTP2Frame(type: HTTP2Frame.goAway, flags: 0, stream: 0, payload: [0, 0, 0, UInt8(last), 0, 0, 0, 0]).encoded(), after: 0)
        case .refuseStream:
            network.answered()
            if let stream { deliver(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: stream, payload: [0, 0, 0, 7]).encoded(), after: 0) }
        }
    }
    private func respond(_ stream: UInt32?, _ body: Data, after delay: TimeInterval) {
        let bytes: [UInt8]
        if let stream {
            let block =
                HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
                + HPACKEncoder.literal(nameIndex: 28, value: String(body.count))
            bytes =
                HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: stream, payload: block).encoded()
                + HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: stream, payload: Array(body)).encoded()
        } else {
            bytes =
                Array(
                    ("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: "
                        + "\(body.count)\r\n\(network.closeAfterAnswer ? "Connection: close\r\n" : "")\r\n")
                        .utf8) + Array(body)
        }
        lock.lock()
        let queue = self.queue
        lock.unlock()
        after(delay, on: queue) { [self] in
            network.answered()
            deliver(bytes, after: 0)
            if stream == nil, network.closeAfterAnswer { serverHangsUp() }
        }
    }
}

final class ConnectionPoolTests: XCTestCase, @unchecked Sendable {
    /// The client's time: request deadlines and idle timeouts.
    private let clock = ManualClock()
    private func endpoint(_ name: String = "resolver.test", pin: Data? = nil) throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: name, url: URL(string: "https://\(name)/dns-query"), spkiSHA256: pin, bootstrapAddress: "192.0.2.7")
    }
    private func transport(_ network: ScriptedNetwork, idle: TimeInterval = 30) -> HTTPSDNSTransport {
        HTTPSDNSTransport(linkFactory: network, idleTimeout: idle, clock: clock)
    }
    private func ask(_ transport: HTTPSDNSTransport, id: UInt16, endpoint: ResolverEndpoint? = nil, timeout: TimeInterval = 5) async throws -> Data {
        try await transport.exchange(queryPacket(id: id), endpoint: try endpoint ?? self.endpoint(), timeout: timeout)
    }
    private func askAll(_ transport: HTTPSDNSTransport, count: Int, timeout: TimeInterval = 5) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<count {
                group.addTask {
                    let id = UInt16(0x100 + n)
                    let response = try await self.ask(transport, id: id, timeout: timeout)
                    XCTAssertEqual(response, queryPacket(id: id, response: true))
                }
            }
            try await group.waitForAll()
        }
    }

    // MARK: HTTP/2

    func testSequentialQueriesOverHTTP2UseOneConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<6 {
            let response = try await ask(transport, id: UInt16(n))
            XCTAssertEqual(response, queryPacket(id: UInt16(n), response: true), "the app-facing transaction ID is still restored per query")
        }
        XCTAssertEqual(network.linkCount, 1)
        XCTAssertEqual(network.seen.map(\.stream), [1, 3, 5, 7, 9, 11], "six streams on one connection")
        XCTAssertTrue(network.seen.allSatisfy { $0.query.prefix(2) == Data([0, 0]) }, "wire ID zero on every reused exchange")
    }

    func testConcurrentQueriesOverHTTP2AreMultiplexedOnOneConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n <= 8 ? .answerAfter(0.15) : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let eight = Task { try await self.askAll(transport, count: 8) }
        await network.serverClock.waitForSleepers(8)  // all eight are on the wire and the server is holding every answer
        network.serverClock.advance(by: 0.15)
        try await eight.value
        XCTAssertEqual(network.linkCount, 1)
        XCTAssertEqual(network.maximumInFlight, 8, "all eight were outstanding together")
        XCTAssertEqual(Set(network.seen.compactMap(\.stream)).count, 8)
        // And the same connection serves a later query.
        _ = try await ask(transport, id: 1)
        XCTAssertEqual(network.linkCount, 1)
    }

    func testClosedConnectionTriggersOneReconnectAndTheQuerySucceeds() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 2 ? .closeConnection : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        let response = try await ask(transport, id: 2)  // reaches a connection the server has dropped
        XCTAssertEqual(response, queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 2, "exactly one reconnect")
        XCTAssertEqual(network.seen.map(\.link), [0, 0, 1])
        XCTAssertTrue(network.links[0].closedByClient)
        _ = try await ask(transport, id: 3)
        XCTAssertEqual(network.linkCount, 2, "the new connection is reused")
    }

    func testGoAwayMovesTheUnprocessedQueryToANewConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 2 ? .goAway(lastStream: 1) : .answer }  // stream 3 was not processed
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        try await assertEqual(try await ask(transport, id: 2), queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 2)
        XCTAssertTrue(network.links[0].closedByClient, "a drained GOAWAY connection is closed, not kept")
    }

    func testRefusedStreamIsRepeatedOnce() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .refuseStream : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        try await assertEqual(try await ask(transport, id: 4), queryPacket(id: 4, response: true))
        XCTAssertEqual(network.seen.count, 2)
    }

    func testRetryIsLimitedToOneAndAFreshConnectionThatFailsIsNotRetried() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { link, n in link == 0 && n == 1 ? .answer : .closeConnection }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        do {
            _ = try await ask(transport, id: 2)
            XCTFail("answered")
        } catch { guard case ResolverError.transport = error else { return XCTFail("\(error)") } }
        XCTAssertEqual(network.linkCount, 2, "one retry, then the error is reported")
        XCTAssertEqual(network.seen.count, 3)
        // A connection that never delivered anything is not retried at all.
        let broken = ScriptedNetwork(applicationProtocol: "h2")
        broken.react = { _, _ in .closeConnection }
        let second = self.transport(broken)
        defer { second.closeConnections() }
        do {
            _ = try await ask(second, id: 1)
            XCTFail("answered")
        } catch { guard case ResolverError.transport = error else { return XCTFail("\(error)") } }
        XCTAssertEqual(broken.linkCount, 1)
    }

    func testIdleConnectionIsClosedAfterTheTimeoutAndAnActiveOneIsNot() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network, idle: 0.5)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.3)
        XCTAssertFalse(network.links[0].closedByClient, "still inside the idle window")
        _ = try await ask(transport, id: 2)  // restarts the idle clock
        await clock.waitForSleepers(1)
        clock.advance(by: 0.3)
        XCTAssertFalse(network.links[0].closedByClient, "the second query restarted the clock")
        XCTAssertEqual(network.linkCount, 1)
        clock.advance(by: 0.6)
        await until("the idle connection to be closed") { network.links[0].closedByClient }
        _ = try await ask(transport, id: 3)
        XCTAssertEqual(network.linkCount, 2)
    }

    func testServerClosingAnIdleConnectionIsNoticedBeforeTheNextQuery() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        network.links[0].serverHangsUp()
        await until("the client to drop the connection the server closed") { network.links[0].closedByClient }
        try await assertEqual(try await ask(transport, id: 2), queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 2)
        XCTAssertEqual(network.seen.count, 2, "no request was lost on the dead connection, so nothing was repeated")
    }

    func testOneQueryTimingOutLeavesTheSharedConnectionInUse() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let first = Task { try await self.ask(transport, id: 1, timeout: 0.4) }
        await until("the query to reach the server") { network.seen.count == 1 }
        clock.advance(by: 0.4)
        do {
            _ = try await first.value
            XCTFail("answered")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
        try await assertEqual(try await ask(transport, id: 2), queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 1, "the other streams' connection survives one query's deadline")
        XCTAssertEqual(network.resetStreams, [1], "the server was told to stop working on the abandoned stream")
    }

    func testCancellationResetsOnlyThatStream() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.react = { _, n in n == 1 ? .silence : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let task = Task { try await self.ask(transport, id: 1, timeout: 30) }
        await until("the query to reach the server") { network.seen.count == 1 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try await assertEqual(try await ask(transport, id: 2), queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 1)
        XCTAssertEqual(network.resetStreams, [1])
    }

    func testEndpointsAreNeverSharedAcrossNamesOrPins() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1, endpoint: try endpoint("one.test"))
        _ = try await ask(transport, id: 2, endpoint: try endpoint("one.test"))
        XCTAssertEqual(network.linkCount, 1)
        _ = try await ask(transport, id: 3, endpoint: try endpoint("two.test"))
        XCTAssertEqual(network.linkCount, 2, "another name needs its own authenticated connection")
        _ = try await ask(transport, id: 4, endpoint: try endpoint("one.test", pin: Data(repeating: 7, count: 32)))
        XCTAssertEqual(network.linkCount, 3, "a different pin is a different connection: a connection authenticated for one pin is never reused for another")
        _ = try await ask(transport, id: 5, endpoint: try endpoint("one.test", pin: Data(repeating: 7, count: 32)))
        XCTAssertEqual(network.linkCount, 3)
    }

    func testFailureToConnectFailsEveryWaitingQueryWithoutReconnecting() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.failToConnect = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        var failures = 0
        await withTaskGroup(of: Bool.self) { group in
            for n in 0..<4 {
                group.addTask {
                    do {
                        _ = try await self.ask(transport, id: UInt16(n))
                        return false
                    } catch {
                        if case ResolverError.transport = error { return true }
                        return false
                    }
                }
            }
            for await failed in group where failed { failures += 1 }
        }
        XCTAssertEqual(failures, 4, "every waiting query learns the connect error")
        XCTAssertLessThanOrEqual(network.linkCount, 4, "no reconnect loop")
    }

    func testLinkFactoryErrorReachesTheCaller() async throws {
        let network = ScriptedNetwork(applicationProtocol: "h2")
        network.refuseLinks = true
        let transport = transport(network)
        do {
            _ = try await ask(transport, id: 1)
            XCTFail("answered")
        } catch { XCTAssertEqual(error as? ResolverError, .invalidEndpoint) }
    }

    // MARK: HTTP/1.1

    func testSequentialQueriesOverHTTP11UseOneKeepAliveConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<5 { try await assertEqual(try await ask(transport, id: UInt16(n)), queryPacket(id: UInt16(n), response: true)) }
        XCTAssertEqual(network.linkCount, 1)
        XCTAssertEqual(network.seen.count, 5)
        XCTAssertTrue(network.seen.allSatisfy { !$0.head.lowercased().contains("connection:") }, "keep-alive requests do not ask the server to close")
    }

    func testHTTP11OpensASecondConnectionOnlyWhileTheFirstIsBusyAndCapsAtFour() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.react = { _, _ in .answerAfter(0.1) }
        let transport = transport(network)
        defer { transport.closeConnections() }
        let pair = Task { try await self.askAll(transport, count: 2) }
        await network.serverClock.waitForSleepers(2)  // both queries are held by the server, so they overlap
        network.serverClock.advance(by: 0.1)
        try await pair.value
        XCTAssertEqual(network.linkCount, 2, "two overlapping queries need two connections")
        network.react = { _, _ in .answer }
        for n in 0..<3 { _ = try await ask(transport, id: UInt16(n)) }
        XCTAssertEqual(network.linkCount, 2, "sequential queries reuse them")
        network.react = { _, _ in .answerAfter(0.1) }
        let nine = Task { try await self.askAll(transport, count: 9) }
        for inFlight in [4, 4, 1] {  // four connections serve nine queries in three rounds
            await network.serverClock.waitForSleepers(inFlight)
            network.serverClock.advance(by: 0.1)
        }
        try await nine.value
        XCTAssertEqual(network.linkCount, 4, "never more than four")
        XCTAssertEqual(network.maximumInFlight, 4)
        XCTAssertEqual(network.seen.count, 2 + 3 + 9)
    }

    func testHTTP11ServerClosingAfterEachAnswerGetsANewConnectionPerQuery() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.closeAfterAnswer = true
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<4 { try await assertEqual(try await ask(transport, id: UInt16(n)), queryPacket(id: UInt16(n), response: true)) }
        XCTAssertEqual(network.linkCount, 4, "`Connection: close` is honoured")
        XCTAssertEqual(network.seen.count, 4, "and nothing is repeated")
    }

    func testHTTP11StaleConnectionIsRetriedOnceOnAFreshOne() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        network.react = { link, n in link == 0 && n == 2 ? .closeConnection : .answer }
        let transport = transport(network)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        try await assertEqual(try await ask(transport, id: 2), queryPacket(id: 2, response: true))
        XCTAssertEqual(network.linkCount, 2)
        XCTAssertEqual(network.seen.map(\.link), [0, 0, 1])
    }

    func testHTTP11IdleTimeoutAndCancellationCloseTheConnection() async throws {
        let network = ScriptedNetwork(applicationProtocol: "http/1.1")
        let transport = transport(network, idle: 0.3)
        defer { transport.closeConnections() }
        _ = try await ask(transport, id: 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.8)
        await until("the idle connection to be closed") { network.links[0].closedByClient }
        network.react = { _, _ in .silence }
        let task = Task { try await self.ask(transport, id: 2, timeout: 30) }
        await until("the query to reach the server") { network.seen.count == 2 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("answered")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await until("the abandoned HTTP/1.1 connection to be closed") { network.links[1].closedByClient }
        XCTAssertTrue(network.links[1].closedByClient, "an HTTP/1.1 connection with an abandoned request cannot be reused")
    }

    func testNoALPNResultMeansHTTP11() async throws {
        let network = ScriptedNetwork(applicationProtocol: nil)
        let transport = transport(network)
        defer { transport.closeConnections() }
        for n in 0..<3 { _ = try await ask(transport, id: UInt16(n)) }
        XCTAssertEqual(network.linkCount, 1)
        XCTAssertTrue(network.seen.allSatisfy { $0.stream == nil })
    }
}

// MARK: URLSession path

private final class CountingURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((Int) throws -> Data)?
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var urls: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests += 1
        let number = Self.requests
        Self.urls.append(request.url?.absoluteString ?? "")
        let handler = Self.handler
        Self.lock.unlock()
        do {
            let reply = try handler!(number)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/dns-message", "Content-Length": String(reply.count)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func reset(_ handler: @escaping (Int) throws -> Data) {
        lock.lock()
        self.handler = handler
        requests = 0
        urls = []
        lock.unlock()
    }
}
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class URLSessionReuseTests: XCTestCase, @unchecked Sendable {
    private let clock = ManualClock()
    private func endpoint(_ name: String = "resolver.test") throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: name, url: URL(string: "https://\(name)/dns-query"))
    }
    private func transport(sessions: Counter, idle: TimeInterval = 30) -> HTTPSDNSTransport {
        HTTPSDNSTransport(
            configurationForTesting: {
                _ = sessions.next()
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [CountingURLProtocol.self]
                return config
            }, idleTimeout: idle, clock: clock)
    }
    private let answer: (Int) throws -> Data = { _ in queryPacket(id: 0, response: true) }

    func testSequentialAndConcurrentQueriesShareOneSession() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = Counter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        for n in 0..<5 {
            try await assertEqual(
                try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: try endpoint(), timeout: 5), queryPacket(id: UInt16(n), response: true))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<6 { group.addTask { _ = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: try self.endpoint(), timeout: 5) } }
            try await group.waitForAll()
        }
        XCTAssertEqual(sessions.count, 1, "one URLSession (so one connection pool) for eleven queries")
        XCTAssertEqual(CountingURLProtocol.requests, 11)
    }

    func testEachResolverEndpointGetsItsOwnSession() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = Counter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("one.test"), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("two.test"), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("one.test"), timeout: 5)
        XCTAssertEqual(sessions.count, 2)
    }

    func testLostConnectionOnAReusedSessionIsRepeatedOnceOnANewSession() async throws {
        CountingURLProtocol.reset { number in
            if number == 2 { throw URLError(.networkConnectionLost) }
            return queryPacket(id: 0, response: true)
        }
        let sessions = Counter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(id: 1), endpoint: try endpoint(), timeout: 5)
        try await assertEqual(try await transport.exchange(queryPacket(id: 2), endpoint: try endpoint(), timeout: 5), queryPacket(id: 2, response: true))
        XCTAssertEqual(sessions.count, 2, "the stale session was replaced")
        XCTAssertEqual(CountingURLProtocol.requests, 3)
        _ = try await transport.exchange(queryPacket(id: 3), endpoint: try endpoint(), timeout: 5)
        XCTAssertEqual(sessions.count, 2)
    }

    func testRetryIsLimitedToOneAndNeverHappensOnABrandNewSession() async throws {
        CountingURLProtocol.reset { _ in throw URLError(.networkConnectionLost) }
        let sessions = Counter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        do {
            _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
            XCTFail("answered")
        } catch { guard case ResolverError.transport = error else { return XCTFail("\(error)") } }
        XCTAssertEqual(CountingURLProtocol.requests, 1, "a new connection that fails is a real failure")
        CountingURLProtocol.reset { number in
            if number == 1 { return queryPacket(id: 0, response: true) }
            throw URLError(.networkConnectionLost)
        }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("other.test"), timeout: 5)
        do {
            _ = try await transport.exchange(queryPacket(), endpoint: try endpoint("other.test"), timeout: 5)
            XCTFail("answered")
        } catch { guard case ResolverError.transport = error else { return XCTFail("\(error)") } }
        XCTAssertEqual(CountingURLProtocol.requests, 3, "first query, the failed reuse, and exactly one repeat")
    }

    func testIdleSessionIsClosedAndReplaced() async throws {
        CountingURLProtocol.reset(answer)
        let sessions = Counter()
        let transport = transport(sessions: sessions, idle: 0.3)
        defer { transport.closeConnections() }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        XCTAssertEqual(sessions.count, 1)
        await clock.waitForSleepers(1)  // the session's idle timer
        clock.advance(by: 0.8)
        await until("the idle session to be dropped") { transport.openSessionCount == 0 }
        _ = try await transport.exchange(queryPacket(), endpoint: try endpoint(), timeout: 5)
        XCTAssertEqual(sessions.count, 2, "the idle session was invalidated, so its connection is closed")
    }

    func testTimeoutOfOneQueryDoesNotDisturbTheSession() async throws {
        // The first request is held by the server until the test lets it go (the limit only ends a regression's hang).
        let held = DispatchSemaphore(value: 0)
        CountingURLProtocol.reset { number in
            if number == 1 { _ = held.wait(timeout: .now() + 10) }
            return queryPacket(id: 0, response: true)
        }
        let sessions = Counter()
        let transport = transport(sessions: sessions)
        defer { transport.closeConnections() }
        let first = Task { try await transport.exchange(queryPacket(id: 1), endpoint: try self.endpoint(), timeout: 0.4) }
        await until("the first query to reach the server") { CountingURLProtocol.requests == 1 }
        clock.advance(by: 0.4)
        do {
            _ = try await first.value
            XCTFail("answered")
        } catch { XCTAssertEqual(error as? ResolverError, .timeout) }
        held.signal()
        try await assertEqual(try await transport.exchange(queryPacket(id: 2), endpoint: try endpoint(), timeout: 5), queryPacket(id: 2, response: true))
        XCTAssertEqual(sessions.count, 1)
    }
}

// MARK: Real TLS sockets on loopback

final class LoopbackReuseTests: XCTestCase, @unchecked Sendable {
    private let dohName = "resolver.test"
    private func endpoint(port: UInt16, pin: Data? = nil) throws -> ResolverEndpoint {
        try ResolverEndpoint(
            kind: .https, host: dohName, port: port, url: URL(string: "https://\(dohName):\(port)/dns-query"), spkiSHA256: pin, bootstrapAddress: "127.0.0.1")
    }
    private func server(alpn: [String] = ["h2", "http/1.1"], keepAlive: Bool = false) async throws -> LocalDoHServer {
        let server = try LocalDoHServer(identity: try TestPKI.identity(), alpn: alpn, keepAliveHTTP1: keepAlive) { request in
            .dns(queryPacket(id: UInt16(request.body[0]) << 8 | UInt16(request.body[1]), response: true), huffman: false)
        }
        try await server.start()
        return server
    }
    private func transport(idle: TimeInterval = 30, clock: any WallClock = SystemClock()) throws -> HTTPSDNSTransport {
        HTTPSDNSTransport(testTrustAnchors: [try TestPKI.rootDER()], testVerifyDate: TestPKI.verifyDate, idleTimeout: idle, clock: clock)
    }
    private func burst(_ transport: HTTPSDNSTransport, _ endpoint: ResolverEndpoint, count: Int) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<count {
                group.addTask {
                    let response = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5)
                    XCTAssertEqual(response, queryPacket(id: UInt16(n), response: true))
                }
            }
            try await group.waitForAll()
        }
    }

    func testSequentialAndConcurrentHTTP2QueriesUseOneTLSHandshake() async throws {
        let server = try await server()
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<5 {
            try await assertEqual(
                try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5), queryPacket(id: UInt16(n), response: true))
        }
        try await burst(transport, endpoint, count: 6)
        XCTAssertEqual(server.requests.count, 11)
        XCTAssertEqual(server.handshakeCount, 1, "eleven queries, one connection")
        XCTAssertEqual(server.requests.first?.applicationProtocol, "h2")
    }

    func testHTTP11KeepAliveServerSeesOneHandshakeForSequentialQueries() async throws {
        let server = try await server(alpn: ["http/1.1"], keepAlive: true)
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<5 {
            try await assertEqual(
                try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5), queryPacket(id: UInt16(n), response: true))
        }
        XCTAssertEqual(server.handshakeCount, 1)
        try await burst(transport, endpoint, count: 8)
        XCTAssertLessThanOrEqual(server.handshakeCount, 4, "the pool never opens more than four")
        // A fourth connection opened for the burst may still be finishing its handshake when the burst ends.
        await until("every pooled connection to finish its handshake") { server.handshakeCount == transport.openConnectionCount }
        let afterBurst = server.handshakeCount
        for n in 0..<3 { _ = try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5) }
        XCTAssertEqual(server.handshakeCount, afterBurst, "later queries reuse the pooled connections")
    }

    func testHTTP11ServerThatClosesAfterEachAnswerStillWorks() async throws {
        let server = try await server(alpn: ["http/1.1"])
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        for n in 0..<3 {
            try await assertEqual(
                try await transport.exchange(queryPacket(id: UInt16(n)), endpoint: endpoint, timeout: 5), queryPacket(id: UInt16(n), response: true))
        }
        XCTAssertEqual(server.handshakeCount, 3)
    }

    func testIdleTimeoutClosesTheRealConnection() async throws {
        let server = try await server()
        defer { server.stop() }
        let clock = ManualClock()
        let transport = try transport(idle: 0.4, clock: clock)
        defer { transport.closeConnections() }
        let endpoint = try endpoint(port: server.port)
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        XCTAssertEqual(server.handshakeCount, 1)
        await clock.waitForSleepers(1)  // the idle timer
        clock.advance(by: 0.4)
        await until("the idle connection to be closed") { transport.openConnectionCount == 0 }
        _ = try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 5)
        XCTAssertEqual(server.handshakeCount, 2)
    }

    func testAuthenticationStaysStrictOnEveryNewConnection() async throws {
        let server = try await server()
        defer { server.stop() }
        let transport = try transport()
        defer { transport.closeConnections() }
        let good = try endpoint(port: server.port, pin: try TestPKI.leafSPKIHash())
        _ = try await transport.exchange(queryPacket(), endpoint: good, timeout: 5)
        _ = try await transport.exchange(queryPacket(), endpoint: good, timeout: 5)
        let before = server.requests.count
        // Same server, same name, but a pin the certificate does not match: the pinned connection above is not reused for it.
        let wrong = try endpoint(port: server.port, pin: Data(repeating: 0x42, count: 32))
        do {
            _ = try await transport.exchange(queryPacket(), endpoint: wrong, timeout: 5)
            XCTFail("wrong pin accepted")
        } catch { XCTAssertEqual(error as? ResolverError, .pinMismatch) }
        XCTAssertEqual(server.requests.count, before, "no DNS bytes went over a connection that failed the pin")
        // And a name the certificate does not cover is rejected on its own connection too.
        let other = try ResolverEndpoint(
            kind: .https, host: "other.test", port: server.port, url: URL(string: "https://other.test:\(server.port)/dns-query"), bootstrapAddress: "127.0.0.1")
        do {
            _ = try await transport.exchange(queryPacket(), endpoint: other, timeout: 5)
            XCTFail("accepted a certificate for another name")
        } catch { XCTAssertEqual(error as? ResolverError, .invalidCertificate) }
        XCTAssertEqual(server.requests.count, before)
    }
}
