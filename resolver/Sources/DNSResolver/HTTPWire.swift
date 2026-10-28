import Foundation

// Sans-I/O HTTP/2 (RFC 9113) and HTTP/1.1 (RFC 9112) clients for exactly one DoH exchange (RFC 8484 POST).
// They exist so the DoH bootstrap path can connect to a numeric address through Network.framework while the TLS
// handshake and the HTTP authority use the URL's host name, which URLSession cannot do. The sessions only turn bytes
// into bytes; the connection driver in HTTPSBootstrap.swift owns sockets, deadlines and trust. Original code.

struct DoHRequestTarget: Equatable, Sendable {
    /// Host name as written in the URL, plus `:port` when it is not 443. Used for `:authority` and `Host`.
    let authority: String
    /// Origin-form request target: path plus optional query.
    let pathAndQuery: String

    init(url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https", let host = parts.host, !host.isEmpty else {
            throw ResolverError.invalidEndpoint
        }
        let port = parts.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        authority = host.lowercased() + port
        var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { path += "?" + query }
        guard path.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw ResolverError.invalidEndpoint }
        pathAndQuery = path
    }
}

struct DoHSessionProgress {
    var output = Data()
    /// The validated DNS message body once the response is complete.
    var response: Data?
    /// HTTP/1.1 only: the response was delimited and nothing marks the connection as closing, so another request may follow.
    var connectionReusable = false
}
protocol DoHWireSession {
    /// Bytes to send as soon as the connection is ready.
    mutating func begin() throws -> Data
    mutating func receive(_ data: Data, endOfStream: Bool) throws -> DoHSessionProgress
}

/// Shared response policy, identical to the URLSession path: 2xx only, no redirects, exact DNS media type, 65535 bytes at most.
enum DoHResponseValidation {
    static let maximumBody = 65_535
    static func body(status: Int, contentType: String?, contentLength: Int?, body: Data) throws -> Data {
        if (300...399).contains(status) { throw ResolverError.redirectDenied }
        guard (200...299).contains(status) else { throw ResolverError.httpStatus(status) }
        guard contentType?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == "application/dns-message" else { throw ResolverError.contentType }
        if let contentLength {
            guard contentLength <= maximumBody else { throw ResolverError.oversizedMessage }
            guard contentLength == body.count else { throw ResolverError.transport("HTTP content length does not match body") }
        }
        guard body.count <= maximumBody else { throw ResolverError.oversizedMessage }
        return body
    }
}

// MARK: HTTP/2

struct HTTP2Frame: Equatable {
    static let data: UInt8 = 0, headers: UInt8 = 1, priority: UInt8 = 2, resetStream: UInt8 = 3, settings: UInt8 = 4
    static let pushPromise: UInt8 = 5, ping: UInt8 = 6, goAway: UInt8 = 7, windowUpdate: UInt8 = 8, continuation: UInt8 = 9
    static let endStream: UInt8 = 0x1, ack: UInt8 = 0x1, endHeaders: UInt8 = 0x4, padded: UInt8 = 0x8, priorityFlag: UInt8 = 0x20

    var type: UInt8
    var flags: UInt8
    var stream: UInt32
    var payload: [UInt8]

    func encoded() -> [UInt8] {
        let length = payload.count
        return [
            UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff), type, flags,
            UInt8(stream >> 24 & 0x7f), UInt8(stream >> 16 & 0xff), UInt8(stream >> 8 & 0xff), UInt8(stream & 0xff)
        ] + payload
    }
}

/// Reassembles frames from an arbitrary byte stream.
struct HTTP2FrameBuffer {
    /// Our SETTINGS_MAX_FRAME_SIZE is the protocol default, so a longer frame is a FRAME_SIZE_ERROR.
    var maximumPayload = 16_384
    private var storage: [UInt8] = []
    mutating func append(_ data: Data) { storage.append(contentsOf: data) }
    var bufferedByteCount: Int { storage.count }
    mutating func next() throws -> HTTP2Frame? {
        guard storage.count >= 9 else { return nil }
        let length = Int(storage[0]) << 16 | Int(storage[1]) << 8 | Int(storage[2])
        guard length <= maximumPayload else { throw ResolverError.transport("HTTP/2 frame exceeds the maximum frame size") }
        guard storage.count >= 9 + length else { return nil }
        let stream = UInt32(storage[5] & 0x7f) << 24 | UInt32(storage[6]) << 16 | UInt32(storage[7]) << 8 | UInt32(storage[8])
        let frame = HTTP2Frame(type: storage[3], flags: storage[4], stream: stream, payload: Array(storage[9..<(9 + length)]))
        storage.removeFirst(9 + length)
        return frame
    }
}

/// Sans-I/O HTTP/2 client connection that carries many DoH exchanges as concurrent streams (RFC 9113). Streams are
/// identified to the caller by a tag. It tracks the connection send window, the server's concurrency limit and GOAWAY,
/// and credits every received DATA frame back so a long-lived connection never stalls. A thrown error is fatal for the
/// whole connection; a failure of one exchange is reported in `Progress.completed` and leaves the others running.
struct HTTP2DoHConnection {
    static let connectionPreface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
    static let maximumQuery = 16_384
    /// Most streams we keep open at once, whatever the server permits.
    static let concurrencyCap = 100
    static let maximumStreamID: UInt32 = 0x7fff_fff0
    struct Outcome {
        let tag: Int
        let result: Result<Data, Error>
        /// The server did not process the request (REFUSED_STREAM, or beyond the GOAWAY last-stream ID), so it is safe to repeat.
        let unprocessed: Bool
    }
    struct Progress {
        var output = Data()
        var completed: [Outcome] = []
    }
    private struct Stream {
        let tag: Int
        var finalHeaders = false
        var status = 0
        var contentType: String?
        var contentLength: Int?
        var body = Data()
    }
    private let target: DoHRequestTarget
    private var frames = HTTP2FrameBuffer()
    private var decoder = HPACKDecoder()
    private var sawServerSettings = false
    private var openBlock: (stream: UInt32, fragment: [UInt8], endsStream: Bool)?
    private var streams: [UInt32: Stream] = [:]
    private var queued: [(tag: Int, query: Data)] = []
    private var nextStream: UInt32 = 1
    private var sendWindow = 65_535, peerStreamWindow = 65_535, peerMaxConcurrent = Int.max
    private(set) var goneAway = false

    init(target: DoHRequestTarget) { self.target = target }
    private static func failure(_ text: String) -> ResolverError { .transport("HTTP/2 " + text) }

    /// No new exchange may start: the server sent GOAWAY or the stream IDs are used up.
    var isDraining: Bool { goneAway || nextStream > Self.maximumStreamID }
    var isIdle: Bool { streams.isEmpty && queued.isEmpty }
    var outstanding: Int { streams.count + queued.count }
    /// Tags of exchanges that have not been written to the connection yet.
    var unsentTags: [Int] { queued.map(\.tag) }

    /// Client preface and SETTINGS; send once, before anything else.
    func begin() -> Data {
        // SETTINGS_ENABLE_PUSH = 0, SETTINGS_MAX_HEADER_LIST_SIZE = 16384.
        Data(Self.connectionPreface + HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: [0, 2, 0, 0, 0, 0, 0, 6, 0, 0, 0x40, 0]).encoded())
    }

    /// Starts an exchange as soon as the server's limits allow it (immediately, without waiting for its SETTINGS, while
    /// they are still the defaults). One DATA frame keeps a request inside the default frame size; DNS queries are far smaller.
    mutating func submit(tag: Int, query: Data) throws -> Progress {
        guard query.count <= Self.maximumQuery else { throw ResolverError.oversizedMessage }
        queued.append((tag, query))
        var progress = Progress()
        try flush(into: &progress)
        return progress
    }

    /// Abandons an exchange: an unsent one is dropped, a started one is reset so the server stops working on it.
    mutating func cancel(tag: Int) -> Progress {
        var progress = Progress()
        if let index = queued.firstIndex(where: { $0.tag == tag }) {
            queued.remove(at: index)
        } else if let id = streams.first(where: { $0.value.tag == tag })?.key {
            streams[id] = nil
            progress.output += Data(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: id, payload: [0, 0, 0, 8]).encoded())  // CANCEL
        }
        try? flush(into: &progress)
        return progress
    }

    private mutating func flush(into progress: inout Progress) throws {
        while let next = queued.first, !isDraining, streams.count < min(peerMaxConcurrent, Self.concurrencyCap), sendWindow >= next.query.count {
            queued.removeFirst()
            guard next.query.count <= peerStreamWindow else {
                progress.completed.append(
                    Outcome(tag: next.tag, result: .failure(Self.failure("request exceeds the server's stream window")), unprocessed: false))
                continue
            }
            let id = nextStream
            nextStream += 2
            var block: [UInt8] = []
            block += HPACKEncoder.indexed(3)  // :method: POST
            block += HPACKEncoder.indexed(7)  // :scheme: https
            block += HPACKEncoder.literal(nameIndex: 1, value: target.authority)  // :authority
            block += HPACKEncoder.literal(nameIndex: 4, value: target.pathAndQuery)  // :path
            block += HPACKEncoder.literal(nameIndex: 19, value: "application/dns-message")  // accept
            block += HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")  // content-type
            block += HPACKEncoder.literal(nameIndex: 28, value: String(next.query.count))  // content-length
            guard block.count <= 16_384 else { throw ResolverError.invalidEndpoint }
            progress.output += Data(HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: id, payload: block).encoded())
            progress.output += Data(HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: id, payload: Array(next.query)).encoded())
            sendWindow -= next.query.count
            streams[id] = Stream(tag: next.tag)
        }
    }

    mutating func receive(_ data: Data, endOfStream: Bool) throws -> Progress {
        var progress = Progress()
        frames.append(data)
        while let frame = try frames.next() { try handle(frame, into: &progress) }
        try flush(into: &progress)
        if endOfStream {
            goneAway = true
            failAll(into: &progress, Self.failure("connection closed before the response completed"), unprocessed: false)
        }
        return progress
    }

    private mutating func failAll(into progress: inout Progress, _ error: Error, unprocessed: Bool) {
        for (_, stream) in streams.sorted(by: { $0.key < $1.key }) {
            progress.completed.append(Outcome(tag: stream.tag, result: .failure(error), unprocessed: unprocessed))
        }
        for item in queued { progress.completed.append(Outcome(tag: item.tag, result: .failure(error), unprocessed: true)) }
        streams.removeAll()
        queued.removeAll()
    }
    /// Ends one exchange with an error and tells the server to forget it.
    private mutating func fail(_ id: UInt32, _ error: Error, into progress: inout Progress, reset: Bool = true) {
        guard let stream = streams.removeValue(forKey: id) else { return }
        progress.completed.append(Outcome(tag: stream.tag, result: .failure(error), unprocessed: false))
        if reset { progress.output += Data(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: id, payload: [0, 0, 0, 8]).encoded()) }
    }
    private func opened(_ id: UInt32) -> Bool { id % 2 == 1 && id < nextStream }

    private mutating func handle(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        // The server connection preface is a SETTINGS frame (RFC 9113 section 3.4).
        if !sawServerSettings {
            guard frame.type == HTTP2Frame.settings, frame.flags & HTTP2Frame.ack == 0 else { throw Self.failure("server did not start with SETTINGS") }
        }
        // While a header block is open, only CONTINUATION on the same stream may follow (section 4.3).
        if let open = openBlock {
            guard frame.type == HTTP2Frame.continuation, frame.stream == open.stream else { throw Self.failure("header block interrupted") }
        }
        switch frame.type {
        case HTTP2Frame.settings:
            guard frame.stream == 0 else { throw Self.failure("SETTINGS on a stream") }
            if frame.flags & HTTP2Frame.ack != 0 {
                guard frame.payload.isEmpty else { throw Self.failure("SETTINGS acknowledgement with payload") }
                return
            }
            guard frame.payload.count % 6 == 0 else { throw Self.failure("malformed SETTINGS") }
            for offset in stride(from: 0, to: frame.payload.count, by: 6) {
                let identifier = Int(frame.payload[offset]) << 8 | Int(frame.payload[offset + 1])
                let value =
                    UInt32(frame.payload[offset + 2]) << 24 | UInt32(frame.payload[offset + 3]) << 16 | UInt32(frame.payload[offset + 4]) << 8
                    | UInt32(frame.payload[offset + 5])
                switch identifier {
                case 3: peerMaxConcurrent = Int(value)  // SETTINGS_MAX_CONCURRENT_STREAMS
                case 4:
                    guard value <= 0x7fff_ffff else { throw Self.failure("invalid initial window size") }
                    peerStreamWindow = Int(value)
                default: break
                }
            }
            sawServerSettings = true
            progress.output += Data(HTTP2Frame(type: HTTP2Frame.settings, flags: HTTP2Frame.ack, stream: 0, payload: []).encoded())
        case HTTP2Frame.ping:
            guard frame.stream == 0, frame.payload.count == 8 else { throw Self.failure("malformed PING") }
            if frame.flags & HTTP2Frame.ack == 0 {
                progress.output += Data(HTTP2Frame(type: HTTP2Frame.ping, flags: HTTP2Frame.ack, stream: 0, payload: frame.payload).encoded())
            }
        case HTTP2Frame.windowUpdate:
            guard frame.payload.count == 4 else { throw Self.failure("malformed WINDOW_UPDATE") }
            let increment = Int(frame.payload[0] & 0x7f) << 24 | Int(frame.payload[1]) << 16 | Int(frame.payload[2]) << 8 | Int(frame.payload[3])
            guard increment > 0 else { throw Self.failure("zero WINDOW_UPDATE") }
            if frame.stream == 0 {
                sendWindow += increment
                guard sendWindow <= 0x7fff_ffff else { throw Self.failure("flow-control window overflow") }
            }
        case HTTP2Frame.priority:
            guard frame.payload.count == 5, frame.stream != 0 else { throw Self.failure("malformed PRIORITY") }
        case HTTP2Frame.goAway:
            guard frame.stream == 0, frame.payload.count >= 8 else { throw Self.failure("malformed GOAWAY") }
            let lastStream = UInt32(frame.payload[0] & 0x7f) << 24 | UInt32(frame.payload[1]) << 16 | UInt32(frame.payload[2]) << 8 | UInt32(frame.payload[3])
            let code = UInt32(frame.payload[4]) << 24 | UInt32(frame.payload[5]) << 16 | UInt32(frame.payload[6]) << 8 | UInt32(frame.payload[7])
            goneAway = true
            let error = Self.failure("server closed the connection (GOAWAY \(code))")
            // Streams above the last-stream ID were never processed; the rest may finish unless the server reports an error.
            for id in streams.keys.sorted() where id > lastStream || code != 0 {
                let stream = streams.removeValue(forKey: id)!
                progress.completed.append(Outcome(tag: stream.tag, result: .failure(error), unprocessed: id > lastStream))
            }
            for item in queued { progress.completed.append(Outcome(tag: item.tag, result: .failure(error), unprocessed: true)) }
            queued.removeAll()
        case HTTP2Frame.resetStream:
            guard frame.stream != 0, frame.payload.count == 4 else { throw Self.failure("malformed RST_STREAM") }
            let code = UInt32(frame.payload[0]) << 24 | UInt32(frame.payload[1]) << 16 | UInt32(frame.payload[2]) << 8 | UInt32(frame.payload[3])
            if let stream = streams.removeValue(forKey: frame.stream) {
                // 7 = REFUSED_STREAM
                progress.completed.append(Outcome(tag: stream.tag, result: .failure(Self.failure("stream reset (code \(code))")), unprocessed: code == 7))
            }
        case HTTP2Frame.pushPromise:
            throw Self.failure("unexpected PUSH_PROMISE")
        case HTTP2Frame.headers:
            guard opened(frame.stream) else { throw Self.failure("HEADERS on an unexpected stream") }
            var payload = frame.payload[...]
            var padding = 0
            if frame.flags & HTTP2Frame.padded != 0 {
                guard let first = payload.first else { throw Self.failure("malformed HEADERS") }
                padding = Int(first)
                payload = payload.dropFirst()
            }
            if frame.flags & HTTP2Frame.priorityFlag != 0 {
                guard payload.count >= 5 else { throw Self.failure("malformed HEADERS") }
                payload = payload.dropFirst(5)
            }
            guard padding <= payload.count else { throw Self.failure("padding exceeds HEADERS payload") }
            let fragment = Array(payload.dropLast(padding))
            let endsStream = frame.flags & HTTP2Frame.endStream != 0
            if frame.flags & HTTP2Frame.endHeaders != 0 {
                try completeHeaders(fragment, stream: frame.stream, endsStream: endsStream, into: &progress)
            } else {
                openBlock = (frame.stream, fragment, endsStream)
            }
        case HTTP2Frame.continuation:
            guard var open = openBlock, frame.stream == open.stream else { throw Self.failure("unexpected CONTINUATION") }
            open.fragment += frame.payload
            guard open.fragment.count <= 16_384 else { throw Self.failure("header block too large") }
            if frame.flags & HTTP2Frame.endHeaders != 0 {
                openBlock = nil
                try completeHeaders(open.fragment, stream: open.stream, endsStream: open.endsStream, into: &progress)
            } else {
                openBlock = open
            }
        case HTTP2Frame.data:
            guard opened(frame.stream) else { throw Self.failure("DATA on an unexpected stream") }
            var payload = frame.payload[...]
            var padding = 0
            if frame.flags & HTTP2Frame.padded != 0 {
                guard let first = payload.first else { throw Self.failure("malformed DATA") }
                padding = Int(first)
                payload = payload.dropFirst()
            }
            guard padding <= payload.count else { throw Self.failure("padding exceeds DATA payload") }
            let ends = frame.flags & HTTP2Frame.endStream != 0
            // Credit everything received (padding included) back to the server so the connection window never runs dry.
            if !frame.payload.isEmpty {
                let credit = UInt32(frame.payload.count)
                let update = [UInt8(credit >> 24 & 0x7f), UInt8(credit >> 16 & 0xff), UInt8(credit >> 8 & 0xff), UInt8(credit & 0xff)]
                progress.output += Data(HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: 0, payload: update).encoded())
                if !ends, streams[frame.stream] != nil {
                    progress.output += Data(HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: frame.stream, payload: update).encoded())
                }
            }
            guard var stream = streams[frame.stream] else { return }  // an exchange we abandoned
            guard stream.finalHeaders else {
                fail(frame.stream, Self.failure("DATA before the response headers"), into: &progress)
                return
            }
            stream.body.append(contentsOf: payload.dropLast(padding))
            streams[frame.stream] = stream
            guard stream.body.count <= DoHResponseValidation.maximumBody else {
                fail(frame.stream, ResolverError.oversizedMessage, into: &progress)
                return
            }
            if ends { finish(frame.stream, into: &progress) }
        default:
            break  // unknown frame types are ignored (section 4.1)
        }
    }

    private mutating func completeHeaders(_ fragment: [UInt8], stream id: UInt32, endsStream: Bool, into progress: inout Progress) throws {
        let headers: [HPACKHeader]
        // Every block goes through the decoder, even for an abandoned stream, because the dynamic table is per connection.
        do { headers = try decoder.decode(fragment) } catch { throw Self.failure("header compression error (\(error))") }
        guard var stream = streams[id] else { return }
        if stream.finalHeaders {
            // Trailers: decoded to keep the compression state, otherwise ignored.
            guard endsStream else {
                fail(id, Self.failure("trailers without END_STREAM"), into: &progress)
                return
            }
            finish(id, into: &progress)
            return
        }
        var parsedStatus: Int?
        var sawRegular = false
        var type: String?
        var length: Int?
        for header in headers {
            if header.name.hasPrefix(":") {
                guard !sawRegular, header.name == ":status", parsedStatus == nil, header.value.utf8.count == 3, let code = Int(header.value) else {
                    fail(id, Self.failure("malformed pseudo-header"), into: &progress)
                    return
                }
                parsedStatus = code
            } else {
                sawRegular = true
                if header.name == "content-type", type == nil { type = header.value }
                if header.name == "content-length" {
                    guard let value = Int(header.value), value >= 0, length == nil || length == value else {
                        fail(id, Self.failure("malformed content-length"), into: &progress)
                        return
                    }
                    length = value
                }
            }
        }
        guard let code = parsedStatus else {
            fail(id, Self.failure("response without :status"), into: &progress)
            return
        }
        if (100...199).contains(code) {
            if endsStream { fail(id, Self.failure("informational response ended the stream"), into: &progress) }
            return
        }
        stream.status = code
        stream.contentType = type
        stream.contentLength = length
        stream.finalHeaders = true
        streams[id] = stream
        if endsStream { finish(id, into: &progress) }
    }

    private mutating func finish(_ id: UInt32, into progress: inout Progress) {
        guard let stream = streams.removeValue(forKey: id) else { return }
        let result = Result {
            try DoHResponseValidation.body(status: stream.status, contentType: stream.contentType, contentLength: stream.contentLength, body: stream.body)
        }
        progress.completed.append(Outcome(tag: stream.tag, result: result, unprocessed: false))
    }
}

/// One exchange on a connection of its own (stream 1): the one-shot form of `HTTP2DoHConnection`.
struct HTTP2DoHSession: DoHWireSession {
    static let connectionPreface = HTTP2DoHConnection.connectionPreface
    static let maximumQuery = HTTP2DoHConnection.maximumQuery
    private var connection: HTTP2DoHConnection
    private let query: Data
    private var finished = false

    init(target: DoHRequestTarget, query: Data) {
        connection = HTTP2DoHConnection(target: target)
        self.query = query
    }

    mutating func begin() throws -> Data { connection.begin() + (try connection.submit(tag: 0, query: query)).output }

    mutating func receive(_ data: Data, endOfStream: Bool) throws -> DoHSessionProgress {
        var progress = DoHSessionProgress()
        guard !finished else { return progress }
        let step = try connection.receive(data, endOfStream: endOfStream)
        progress.output = step.output
        if let outcome = step.completed.first {
            finished = true
            progress.response = try outcome.result.get()
        }
        return progress
    }
}

// MARK: HTTP/1.1

struct HTTP1DoHSession: DoHWireSession {
    private enum Phase { case head, fixed(Int), chunkSize, chunkData(Int), chunkDataEnd, trailers, untilClose, done }
    private let target: DoHRequestTarget
    private let query: Data
    private var phase = Phase.head
    private var buffer: [UInt8] = []
    private var status = 0
    private var contentType: String?
    private var contentLength: Int?
    private var body = Data()
    private var serverClosing = false
    /// Keep-alive: no `Connection: close` request header, and the connection may carry the next exchange.
    private let keepAlive: Bool
    static let maximumHead = 16_384

    init(target: DoHRequestTarget, query: Data, keepAlive: Bool = false) {
        self.target = target
        self.query = query
        self.keepAlive = keepAlive
    }
    private static func failure(_ text: String) -> ResolverError { .transport("HTTP/1.1 " + text) }

    mutating func begin() throws -> Data {
        let head =
            "POST \(target.pathAndQuery) HTTP/1.1\r\nHost: \(target.authority)\r\nAccept: application/dns-message\r\nContent-Type: "
            + "application/dns-message\r\nContent-Length: \(query.count)\r\n\(keepAlive ? "" : "Connection: close\r\n")\r\n"
        return Data(head.utf8) + query
    }

    mutating func receive(_ data: Data, endOfStream: Bool) throws -> DoHSessionProgress {
        var progress = DoHSessionProgress()
        if case .done = phase { return progress }
        buffer.append(contentsOf: data)
        while try step() {}
        if case .done = phase {
            progress.response = try DoHResponseValidation.body(status: status, contentType: contentType, contentLength: contentLength, body: body)
            progress.connectionReusable = keepAlive && !serverClosing && !endOfStream && buffer.isEmpty
            return progress
        }
        if endOfStream {
            if case .untilClose = phase {
                phase = .done
                progress.response = try DoHResponseValidation.body(status: status, contentType: contentType, contentLength: nil, body: body)
                return progress
            }
            throw Self.failure("connection closed before the response completed")
        }
        return progress
    }

    private func lineEnd(from start: Int = 0) -> Int? {
        guard buffer.count >= start + 2 else { return nil }
        for index in start..<(buffer.count - 1) where buffer[index] == 13 && buffer[index + 1] == 10 { return index }
        return nil
    }

    /// Advances the state machine by one unit; returns whether it can continue with the data it has.
    private mutating func step() throws -> Bool {
        switch phase {
        case .head:
            guard let end = headEnd() else {
                guard buffer.count <= Self.maximumHead else { throw Self.failure("response header too large") }
                return false
            }
            let head = Array(buffer[0..<end])
            buffer.removeFirst(end + 4)
            try parseHead(head)
            return true
        case .fixed(let remaining):
            let take = min(remaining, buffer.count)
            body.append(contentsOf: buffer.prefix(take))
            buffer.removeFirst(take)
            if take == remaining {
                phase = .done
                return false
            }
            phase = .fixed(remaining - take)
            return false
        case .chunkSize:
            guard let end = lineEnd() else {
                guard buffer.count <= 1024 else { throw Self.failure("chunk header too large") }
                return false
            }
            let line = String(decoding: buffer[0..<end], as: UTF8.self)
            buffer.removeFirst(end + 2)
            let digits = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0].trimmingCharacters(in: .whitespaces)
            guard !digits.isEmpty, digits.count <= 8, digits.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }),
                let size = Int(digits, radix: 16)
            else { throw Self.failure("malformed chunk size") }
            guard body.count + size <= DoHResponseValidation.maximumBody else { throw ResolverError.oversizedMessage }
            phase = size == 0 ? .trailers : .chunkData(size)
            return true
        case .chunkData(let remaining):
            let take = min(remaining, buffer.count)
            body.append(contentsOf: buffer.prefix(take))
            buffer.removeFirst(take)
            phase = take == remaining ? .chunkDataEnd : .chunkData(remaining - take)
            return take == remaining
        case .chunkDataEnd:
            guard buffer.count >= 2 else { return false }
            guard buffer[0] == 13, buffer[1] == 10 else { throw Self.failure("chunk not terminated") }
            buffer.removeFirst(2)
            phase = .chunkSize
            return true
        case .trailers:
            guard let end = lineEnd() else {
                guard buffer.count <= Self.maximumHead else { throw Self.failure("trailer too large") }
                return false
            }
            buffer.removeFirst(end + 2)
            if end == 0 {
                phase = .done
                return false
            }
            return true  // trailer fields are ignored
        case .untilClose:
            body.append(contentsOf: buffer)
            buffer.removeAll()
            guard body.count <= DoHResponseValidation.maximumBody else { throw ResolverError.oversizedMessage }
            return false
        case .done:
            return false
        }
    }

    private func headEnd() -> Int? {
        guard buffer.count >= 4 else { return nil }
        for index in 0...(buffer.count - 4) where buffer[index] == 13 && buffer[index + 1] == 10 && buffer[index + 2] == 13 && buffer[index + 3] == 10 {
            return index
        }
        return nil
    }

    private mutating func parseHead(_ head: [UInt8]) throws {
        let text = String(decoding: head, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard statusLine.count >= 2, statusLine[0] == "HTTP/1.1" || statusLine[0] == "HTTP/1.0", statusLine[1].utf8.count == 3, let code = Int(statusLine[1])
        else { throw Self.failure("malformed status line") }
        var closing = statusLine[0] == "HTTP/1.0"  // HTTP/1.0 connections close unless the peer says otherwise; we do not rely on that
        var lengths: [Int] = []
        var chunked = false
        var sawTransferEncoding = false
        var type: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex, !line.hasPrefix(" "), !line.hasPrefix("\t") else {
                throw Self.failure("malformed header field")
            }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length":
                guard !value.isEmpty, value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), value.count <= 9, let length = Int(value) else {
                    throw Self.failure("malformed content-length")
                }
                lengths.append(length)
            case "transfer-encoding":
                sawTransferEncoding = true
                guard value.lowercased() == "chunked" else { throw Self.failure("unsupported transfer coding") }
                chunked = true
            case "content-type": if type == nil { type = value }
            case "connection":
                if value.lowercased().split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "close" }) { closing = true }
            default: break
            }
        }
        // 1xx responses precede the final one and carry no body.
        if (100...199).contains(code) {
            guard code != 101 else { throw Self.failure("unexpected protocol switch") }
            phase = .head
            return
        }
        guard Set(lengths).count <= 1 else { throw Self.failure("conflicting content-length") }
        guard !(sawTransferEncoding && !lengths.isEmpty) else { throw Self.failure("both content-length and transfer-encoding") }
        status = code
        contentType = type
        contentLength = lengths.first
        serverClosing = closing
        if code == 204 || code == 304 {
            phase = .done
        } else if chunked {
            phase = .chunkSize
        } else if let length = lengths.first {
            guard length <= DoHResponseValidation.maximumBody else { throw ResolverError.oversizedMessage }
            phase = length == 0 ? .done : .fixed(length)
        } else {
            phase = .untilClose
        }
    }
}
