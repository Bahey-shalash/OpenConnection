import Foundation

// Sans-I/O HTTP/2 (RFC 9113) client for DoH: the frame codec and the connection state machine. See DoHWire.swift.

/// One HTTP/2 frame (RFC 9113 section 4.1): the nine-byte header fields and the payload, with readers for its big-endian words.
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

    /// The big-endian 32-bit word at `offset` of the payload. The caller has checked that four bytes are there.
    func word(at offset: Int) -> UInt32 {
        payload.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    /// The big-endian 16-bit word at `offset` of the payload. The caller has checked that two bytes are there.
    func halfWord(at offset: Int) -> UInt16 {
        payload.withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }

    /// The payload of a WINDOW_UPDATE that grants `credit` bytes (the top bit is reserved).
    static func windowIncrement(_ credit: UInt32) -> [UInt8] {
        [UInt8(credit >> 24 & 0x7f), UInt8(credit >> 16 & 0xff), UInt8(credit >> 8 & 0xff), UInt8(credit & 0xff)]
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
        /// Queues `frame` to be written to the connection.
        mutating func send(_ frame: HTTP2Frame) { output += Data(frame.encoded()) }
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
    /// Whether a PING of ours is unanswered; one at a time is enough.
    private var awaitsPong = false

    init(target: DoHRequestTarget) { self.target = target }
    fileprivate static func failure(_ text: String) -> ResolverError { .transport("HTTP/2 " + text) }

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
            progress.send(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: id, payload: [0, 0, 0, 8]))  // CANCEL
            // The server owes nothing for a stream that was reset. The PING gives it something to answer, so that a connection that works can
            // be told from a dead one (RFC 9113 section 6.7).
            if !awaitsPong {
                awaitsPong = true
                progress.send(HTTP2Frame(type: HTTP2Frame.ping, flags: 0, stream: 0, payload: Array(repeating: 0, count: 8)))
            }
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
            progress.send(HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: id, payload: block))
            progress.send(HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: id, payload: Array(next.query)))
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
        if reset { progress.send(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: id, payload: [0, 0, 0, 8])) }
    }
    private func opened(_ id: UInt32) -> Bool { id % 2 == 1 && id < nextStream }

    /// Dispatches one received frame to the method of its type. Unknown types are ignored (section 4.1).
    private mutating func handle(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        try admit(frame)
        switch frame.type {
        case HTTP2Frame.settings: try settings(frame, into: &progress)
        case HTTP2Frame.ping: try ping(frame, into: &progress)
        case HTTP2Frame.windowUpdate: try windowUpdate(frame)
        case HTTP2Frame.priority: try priority(frame)
        case HTTP2Frame.goAway: try goAway(frame, into: &progress)
        case HTTP2Frame.resetStream: try resetStream(frame, into: &progress)
        case HTTP2Frame.pushPromise: throw Self.failure("unexpected PUSH_PROMISE")
        case HTTP2Frame.headers: try headers(frame, into: &progress)
        case HTTP2Frame.continuation: try continuation(frame, into: &progress)
        case HTTP2Frame.data: try data(frame, into: &progress)
        default: break
        }
    }

    /// The two ordering rules that apply to every frame: the server starts with SETTINGS (RFC 9113 section 3.4), and while a header
    /// block is open only CONTINUATION on the same stream may follow (section 4.3).
    private func admit(_ frame: HTTP2Frame) throws {
        if !sawServerSettings {
            guard frame.type == HTTP2Frame.settings, frame.flags & HTTP2Frame.ack == 0 else { throw Self.failure("server did not start with SETTINGS") }
        }
        if let open = openBlock {
            guard frame.type == HTTP2Frame.continuation, frame.stream == open.stream else { throw Self.failure("header block interrupted") }
        }
    }

    private mutating func settings(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard frame.stream == 0 else { throw Self.failure("SETTINGS on a stream") }
        if frame.flags & HTTP2Frame.ack != 0 {
            guard frame.payload.isEmpty else { throw Self.failure("SETTINGS acknowledgement with payload") }
            return
        }
        guard frame.payload.count % 6 == 0 else { throw Self.failure("malformed SETTINGS") }
        for offset in stride(from: 0, to: frame.payload.count, by: 6) {
            let value = frame.word(at: offset + 2)
            switch frame.halfWord(at: offset) {
            case 3: peerMaxConcurrent = Int(value)  // SETTINGS_MAX_CONCURRENT_STREAMS
            case 4:
                guard value <= 0x7fff_ffff else { throw Self.failure("invalid initial window size") }
                peerStreamWindow = Int(value)
            default: break
            }
        }
        sawServerSettings = true
        progress.send(HTTP2Frame(type: HTTP2Frame.settings, flags: HTTP2Frame.ack, stream: 0, payload: []))
    }

    private mutating func ping(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard frame.stream == 0, frame.payload.count == 8 else { throw Self.failure("malformed PING") }
        if frame.flags & HTTP2Frame.ack == 0 {
            progress.send(HTTP2Frame(type: HTTP2Frame.ping, flags: HTTP2Frame.ack, stream: 0, payload: frame.payload))
        } else {
            awaitsPong = false
        }
    }

    private mutating func windowUpdate(_ frame: HTTP2Frame) throws {
        guard frame.payload.count == 4 else { throw Self.failure("malformed WINDOW_UPDATE") }
        let increment = Int(frame.word(at: 0) & 0x7fff_ffff)
        guard increment > 0 else { throw Self.failure("zero WINDOW_UPDATE") }
        if frame.stream == 0 {
            sendWindow += increment
            guard sendWindow <= 0x7fff_ffff else { throw Self.failure("flow-control window overflow") }
        }
    }

    private func priority(_ frame: HTTP2Frame) throws {
        guard frame.payload.count == 5, frame.stream != 0 else { throw Self.failure("malformed PRIORITY") }
    }

    private mutating func goAway(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard frame.stream == 0, frame.payload.count >= 8 else { throw Self.failure("malformed GOAWAY") }
        let lastStream = frame.word(at: 0) & 0x7fff_ffff
        let code = frame.word(at: 4)
        goneAway = true
        let error = Self.failure("server closed the connection (GOAWAY \(code))")
        // Streams above the last-stream ID were never processed; the rest may finish unless the server reports an error.
        for id in streams.keys.sorted() where id > lastStream || code != 0 {
            let stream = streams.removeValue(forKey: id)!
            progress.completed.append(Outcome(tag: stream.tag, result: .failure(error), unprocessed: id > lastStream))
        }
        for item in queued { progress.completed.append(Outcome(tag: item.tag, result: .failure(error), unprocessed: true)) }
        queued.removeAll()
    }

    private mutating func resetStream(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard frame.stream != 0, frame.payload.count == 4 else { throw Self.failure("malformed RST_STREAM") }
        let code = frame.word(at: 0)
        if let stream = streams.removeValue(forKey: frame.stream) {
            // 7 = REFUSED_STREAM
            progress.completed.append(Outcome(tag: stream.tag, result: .failure(Self.failure("stream reset (code \(code))")), unprocessed: code == 7))
        }
    }

    private mutating func headers(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard opened(frame.stream) else { throw Self.failure("HEADERS on an unexpected stream") }
        let fragment = Array(try Self.unpadded(frame, "HEADERS", hasPriorityFields: true))
        let endsStream = frame.flags & HTTP2Frame.endStream != 0
        if frame.flags & HTTP2Frame.endHeaders != 0 {
            try completeHeaders(fragment, stream: frame.stream, endsStream: endsStream, into: &progress)
        } else {
            openBlock = (frame.stream, fragment, endsStream)
        }
    }

    private mutating func continuation(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard var open = openBlock, frame.stream == open.stream else { throw Self.failure("unexpected CONTINUATION") }
        open.fragment += frame.payload
        guard open.fragment.count <= 16_384 else { throw Self.failure("header block too large") }
        if frame.flags & HTTP2Frame.endHeaders != 0 {
            openBlock = nil
            try completeHeaders(open.fragment, stream: open.stream, endsStream: open.endsStream, into: &progress)
        } else {
            openBlock = open
        }
    }

    private mutating func data(_ frame: HTTP2Frame, into progress: inout Progress) throws {
        guard opened(frame.stream) else { throw Self.failure("DATA on an unexpected stream") }
        let body = try Self.unpadded(frame, "DATA", hasPriorityFields: false)
        let ends = frame.flags & HTTP2Frame.endStream != 0
        // Credit everything received (padding included) back to the server so the connection window never runs dry.
        if !frame.payload.isEmpty {
            let update = HTTP2Frame.windowIncrement(UInt32(frame.payload.count))
            progress.send(HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: 0, payload: update))
            if !ends, streams[frame.stream] != nil {
                progress.send(HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: frame.stream, payload: update))
            }
        }
        guard var stream = streams[frame.stream] else { return }  // an exchange we abandoned
        guard stream.finalHeaders else {
            fail(frame.stream, Self.failure("DATA before the response headers"), into: &progress)
            return
        }
        stream.body.append(contentsOf: body)
        streams[frame.stream] = stream
        guard stream.body.count <= DoHResponseValidation.maximumBody else {
            fail(frame.stream, ResolverError.oversizedMessage, into: &progress)
            return
        }
        if ends { finish(frame.stream, into: &progress) }
    }

    /// The payload of a HEADERS or DATA frame without its pad-length byte, its priority fields (HEADERS only) and its padding.
    private static func unpadded(_ frame: HTTP2Frame, _ name: String, hasPriorityFields: Bool) throws -> ArraySlice<UInt8> {
        var payload = frame.payload[...]
        var padding = 0
        if frame.flags & HTTP2Frame.padded != 0 {
            guard let first = payload.first else { throw failure("malformed \(name)") }
            padding = Int(first)
            payload = payload.dropFirst()
        }
        if hasPriorityFields, frame.flags & HTTP2Frame.priorityFlag != 0 {
            guard payload.count >= 5 else { throw failure("malformed \(name)") }
            payload = payload.dropFirst(5)
        }
        guard padding <= payload.count else { throw failure("padding exceeds \(name) payload") }
        return payload.dropLast(padding)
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
        let head: HTTP2ResponseHead
        do { head = try HTTP2ResponseHead(headers) } catch {
            fail(id, error, into: &progress)
            return
        }
        if head.isInformational {
            if endsStream { fail(id, Self.failure("informational response ended the stream"), into: &progress) }
            return
        }
        stream.status = head.status
        stream.contentType = head.contentType
        stream.contentLength = head.contentLength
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

/// The fields of a response header block that matter to DoH, checked against the pseudo-header rules of RFC 9113 section 8.3.
struct HTTP2ResponseHead {
    let status: Int
    let contentType: String?
    let contentLength: Int?

    /// A 1xx response precedes the final one and carries no body.
    var isInformational: Bool { (100...199).contains(status) }

    /// Reads a decoded header block. Throws the transport error that fails the stream: a pseudo-header that is not a single leading
    /// `:status`, a missing `:status`, or a `content-length` that is not a number or repeats with another value.
    init(_ headers: [HPACKHeader]) throws {
        var parsedStatus: Int?
        var sawRegular = false
        var type: String?
        var length: Int?
        for header in headers {
            if header.name.hasPrefix(":") {
                guard !sawRegular, header.name == ":status", parsedStatus == nil, header.value.utf8.count == 3, let code = Int(header.value) else {
                    throw HTTP2DoHConnection.failure("malformed pseudo-header")
                }
                parsedStatus = code
            } else {
                sawRegular = true
                if header.name == "content-type", type == nil { type = header.value }
                if header.name == "content-length" {
                    guard let value = Int(header.value), value >= 0, length == nil || length == value else {
                        throw HTTP2DoHConnection.failure("malformed content-length")
                    }
                    length = value
                }
            }
        }
        guard let code = parsedStatus else { throw HTTP2DoHConnection.failure("response without :status") }
        status = code
        contentType = type
        contentLength = length
    }
}
