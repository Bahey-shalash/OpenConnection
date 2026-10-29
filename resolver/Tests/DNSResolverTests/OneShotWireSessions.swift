import Foundation

@testable import DNSResolver

// The one-shot forms of the wire sessions, for the sans-I/O tests: production drives `HTTP2DoHConnection` and `HTTP1DoHSession` from the
// connection pool, and only the tests want one exchange on a connection of its own (SRP-RES-01).

protocol DoHWireSession {
    /// Bytes to send as soon as the connection is ready.
    mutating func begin() throws -> Data
    mutating func receive(_ data: Data, endOfStream: Bool) throws -> DoHSessionProgress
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

extension HTTP1DoHSession: DoHWireSession {}
