import Clocks
import Foundation
import PortsTestSupport

@testable import DNSResolver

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
    /// HTTP/2: whether the server says it is alive when asked.
    var answersPing = true
    /// The handshake stays unfinished until `finishHandshake`.
    var holdHandshake = false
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
        if !network.holdHandshake { finishHandshake() }
    }
    func finishHandshake() {
        guard let (queue, handler) = lock.withLock({ queue.flatMap { queue in handler.map { (queue, $0) } } }) else { return }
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
            case HTTP2Frame.ping where network.answersPing:
                deliver(HTTP2Frame(type: HTTP2Frame.ping, flags: HTTP2Frame.ack, stream: 0, payload: frame.payload).encoded(), after: 0)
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
