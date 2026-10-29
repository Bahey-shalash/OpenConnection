import Foundation

// Sans-I/O HTTP/1.1 (RFC 9112) client for exactly one DoH exchange (RFC 8484 POST), on a connection that may carry the next one.

/// What a session returns for the bytes it was given: bytes to send, and the response once it is complete.
struct DoHSessionProgress {
    var output = Data()
    /// The validated DNS message body once the response is complete.
    var response: Data?
    /// HTTP/1.1 only: the response was delimited and nothing marks the connection as closing, so another request may follow.
    var connectionReusable = false
}

/// One DoH exchange over HTTP/1.1. With `keepAlive` the same connection can carry the next one.
struct HTTP1DoHSession {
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
