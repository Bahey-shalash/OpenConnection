import XCTest

@testable import DNSResolver

/// SRP-RES-02: what `HTTP2DoHConnection` does with each frame type, one row per rule, so that the per-frame methods keep the exact
/// refusals (and the exact text of each) of the single dispatch they came from.
final class HTTP2FrameDispatchTests: XCTestCase {
    private let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test/dns-query")!)

    private func frame(_ type: UInt8, _ payload: [UInt8] = [], flags: UInt8 = 0, stream: UInt32 = 0) -> [UInt8] {
        HTTP2Frame(type: type, flags: flags, stream: stream, payload: payload).encoded()
    }
    private var serverSettings: [UInt8] { frame(HTTP2Frame.settings) }

    /// A connection with one query (tag 7) on stream 1 whose server settings have not arrived yet.
    private func connection() throws -> HTTP2DoHConnection {
        var connection = HTTP2DoHConnection(target: target)
        _ = connection.begin()
        _ = try connection.submit(tag: 7, query: queryPacket(id: 0))
        return connection
    }
    private func refusal(_ frames: [UInt8]) throws -> ResolverError? {
        var connection = try connection()
        do { _ = try connection.receive(Data(frames), endOfStream: false) } catch { return error as? ResolverError }
        return nil
    }
    private func expect(_ text: String, _ frames: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try refusal(frames), .transport("HTTP/2 " + text), text, file: file, line: line)
    }
    private func setting(_ identifier: UInt16, _ value: UInt32) -> [UInt8] {
        [UInt8(identifier >> 8), UInt8(identifier & 0xff), UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
    }

    func testEveryFrameTypeRefusesItsMalformedForms() throws {
        let ready = serverSettings
        try expect("server did not start with SETTINGS", frame(HTTP2Frame.ping, Array(repeating: 0, count: 8)))
        try expect("SETTINGS on a stream", frame(HTTP2Frame.settings, stream: 1))
        try expect("SETTINGS acknowledgement with payload", ready + frame(HTTP2Frame.settings, [1], flags: HTTP2Frame.ack))
        try expect("malformed SETTINGS", frame(HTTP2Frame.settings, [0, 3, 0, 0, 0]))
        try expect("invalid initial window size", frame(HTTP2Frame.settings, setting(4, 0x8000_0000)))
        try expect("malformed PING", ready + frame(HTTP2Frame.ping, Array(repeating: 0, count: 7)))
        try expect("malformed PING", ready + frame(HTTP2Frame.ping, Array(repeating: 0, count: 8), stream: 1))
        try expect("malformed WINDOW_UPDATE", ready + frame(HTTP2Frame.windowUpdate, [0, 0, 1]))
        try expect("zero WINDOW_UPDATE", ready + frame(HTTP2Frame.windowUpdate, [0x80, 0, 0, 0]))
        try expect("flow-control window overflow", ready + frame(HTTP2Frame.windowUpdate, [0x7f, 0xff, 0xff, 0xff]))
        try expect("malformed PRIORITY", ready + frame(HTTP2Frame.priority, [0, 0, 0, 0], stream: 1))
        try expect("malformed PRIORITY", ready + frame(HTTP2Frame.priority, [0, 0, 0, 0, 1], stream: 0))
        try expect("malformed GOAWAY", ready + frame(HTTP2Frame.goAway, [0, 0, 0, 0, 0, 0, 0]))
        try expect("malformed GOAWAY", ready + frame(HTTP2Frame.goAway, [0, 0, 0, 0, 0, 0, 0, 0], stream: 1))
        try expect("malformed RST_STREAM", ready + frame(HTTP2Frame.resetStream, [0, 0, 0], stream: 1))
        try expect("malformed RST_STREAM", ready + frame(HTTP2Frame.resetStream, [0, 0, 0, 0], stream: 0))
        try expect("unexpected PUSH_PROMISE", ready + frame(HTTP2Frame.pushPromise, [0, 0, 0, 2], flags: HTTP2Frame.endHeaders, stream: 1))
    }

    func testHeadersContinuationAndDataRefuseTheirMalformedForms() throws {
        let ready = serverSettings
        try expect("HEADERS on an unexpected stream", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders, stream: 2))
        try expect("HEADERS on an unexpected stream", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders, stream: 5))
        try expect("malformed HEADERS", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1))
        try expect("malformed HEADERS", ready + frame(HTTP2Frame.headers, [0, 0, 0], flags: HTTP2Frame.endHeaders | HTTP2Frame.priorityFlag, stream: 1))
        try expect("padding exceeds HEADERS payload", ready + frame(HTTP2Frame.headers, [9, 0x88], flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1))
        try expect("unexpected CONTINUATION", ready + frame(HTTP2Frame.continuation, [0x88], flags: HTTP2Frame.endHeaders, stream: 1))
        try expect(
            "header block interrupted", ready + frame(HTTP2Frame.headers, [0x88], stream: 1) + frame(HTTP2Frame.continuation, [0x88], stream: 3))
        try expect(
            "header block too large",
            ready + frame(HTTP2Frame.headers, [0x88], stream: 1) + frame(HTTP2Frame.continuation, Array(repeating: 0x88, count: 16_384), stream: 1))
        try expect("DATA on an unexpected stream", ready + frame(HTTP2Frame.data, [1], stream: 2))
        try expect("malformed DATA", ready + frame(HTTP2Frame.data, [], flags: HTTP2Frame.padded, stream: 1))
        try expect("padding exceeds DATA payload", ready + frame(HTTP2Frame.data, [5, 1, 2], flags: HTTP2Frame.padded, stream: 1))
    }

    func testTheServerSettingsSetTheStreamLimitAndTheStreamWindow() throws {
        var limited = HTTP2DoHConnection(target: target)
        _ = limited.begin()
        _ = try limited.receive(Data(frame(HTTP2Frame.settings, setting(3, 1))), endOfStream: false)
        _ = try limited.submit(tag: 1, query: queryPacket(id: 0))
        _ = try limited.submit(tag: 2, query: queryPacket(id: 0))
        XCTAssertEqual(limited.unsentTags, [2], "one concurrent stream: the second query waits")

        var narrow = HTTP2DoHConnection(target: target)
        _ = narrow.begin()
        _ = try narrow.receive(Data(frame(HTTP2Frame.settings, setting(4, 10))), endOfStream: false)
        let refused = try narrow.submit(tag: 3, query: queryPacket(id: 0))
        XCTAssertEqual(refused.completed.count, 1)
        XCTAssertEqual(refused.completed.first?.result.failure as? ResolverError, .transport("HTTP/2 request exceeds the server's stream window"))
        XCTAssertEqual(refused.completed.first?.unprocessed, false)
    }

    func testGoAwayAndResetReportTheirCodeAndWhetherTheServerProcessedTheStream() throws {
        var goAway = try connection()
        _ = try goAway.submit(tag: 8, query: queryPacket(id: 0))
        let ended = try goAway.receive(Data(serverSettings + frame(HTTP2Frame.goAway, [0, 0, 0, 1, 0, 0, 0, 2])), endOfStream: false)
        XCTAssertTrue(goAway.isDraining)
        XCTAssertEqual(ended.completed.map(\.tag), [7, 8], "a GOAWAY with an error code ends every stream")
        XCTAssertEqual(ended.completed.map(\.unprocessed), [false, true], "only the stream above the last-stream ID was not processed")
        XCTAssertEqual(ended.completed.first?.result.failure as? ResolverError, .transport("HTTP/2 server closed the connection (GOAWAY 2)"))

        var refused = try connection()
        let reset = try refused.receive(Data(serverSettings + frame(HTTP2Frame.resetStream, [0, 0, 0, 7], stream: 1)), endOfStream: false)
        XCTAssertEqual(reset.completed.first?.result.failure as? ResolverError, .transport("HTTP/2 stream reset (code 7)"))
        XCTAssertEqual(reset.completed.first?.unprocessed, true, "REFUSED_STREAM is safe to repeat")
        var other = try connection()
        let cancelled = try other.receive(Data(serverSettings + frame(HTTP2Frame.resetStream, [0, 0, 0, 8], stream: 1)), endOfStream: false)
        XCTAssertEqual(cancelled.completed.first?.result.failure as? ResolverError, .transport("HTTP/2 stream reset (code 8)"))
        XCTAssertEqual(cancelled.completed.first?.unprocessed, false)
    }

    func testPaddedDataIsCreditedInFullToTheConnectionAndTheStream() throws {
        var connection = try connection()
        let block = HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
        let step = try connection.receive(
            Data(
                serverSettings + frame(HTTP2Frame.headers, block, flags: HTTP2Frame.endHeaders, stream: 1)
                    + frame(HTTP2Frame.data, [3, 1, 2, 0, 0, 0], flags: HTTP2Frame.padded, stream: 1)),
            endOfStream: false)
        var buffer = HTTP2FrameBuffer()
        buffer.append(step.output)
        var updates: [(stream: UInt32, credit: UInt32)] = []
        while let next = try buffer.next() {
            if next.type == HTTP2Frame.windowUpdate { updates.append((next.stream, next.payload.reduce(0) { $0 << 8 | UInt32($1) })) }
        }
        XCTAssertEqual(updates.map(\.stream), [0, 1], "padding is credited too, to the connection and to the open stream")
        XCTAssertEqual(updates.map(\.credit), [6, 6])
    }
}

/// The response head rules (RFC 9113 section 8.3) that `HTTP2ResponseHead` applies to a decoded header block.
final class HTTP2ResponseHeadTests: XCTestCase {
    private func header(_ name: String, _ value: String) -> HPACKHeader { HPACKHeader(name: name, value: value) }
    private func refusal(_ headers: [HPACKHeader]) -> ResolverError? {
        do { _ = try HTTP2ResponseHead(headers) } catch { return error as? ResolverError }
        return nil
    }

    func testAFinalHeadCarriesTheStatusTheFirstContentTypeAndTheLength() throws {
        let head = try HTTP2ResponseHead([
            header(":status", "200"), header("content-type", "application/dns-message"), header("content-type", "text/plain"),
            header("content-length", "33"), header("content-length", "33")
        ])
        XCTAssertEqual(head.status, 200)
        XCTAssertEqual(head.contentType, "application/dns-message")
        XCTAssertEqual(head.contentLength, 33)
        XCTAssertFalse(head.isInformational)
        XCTAssertTrue(try HTTP2ResponseHead([header(":status", "103")]).isInformational)
    }

    func testEachBrokenRuleFailsTheStreamWithItsOwnText() {
        let malformedPseudo = ResolverError.transport("HTTP/2 malformed pseudo-header")
        XCTAssertEqual(refusal([header("x", "y"), header(":status", "200")]), malformedPseudo, "a pseudo-header after a regular field")
        XCTAssertEqual(refusal([header(":status", "200"), header(":status", "200")]), malformedPseudo, "two statuses")
        XCTAssertEqual(refusal([header(":path", "/")]), malformedPseudo, "a request pseudo-header in a response")
        XCTAssertEqual(refusal([header(":status", "20")]), malformedPseudo, "a status that is not three digits")
        XCTAssertEqual(refusal([header(":status", "abc")]), malformedPseudo)
        XCTAssertEqual(refusal([header("x", "y")]), .transport("HTTP/2 response without :status"))
        let badLength = ResolverError.transport("HTTP/2 malformed content-length")
        XCTAssertEqual(refusal([header(":status", "200"), header("content-length", "-1")]), badLength)
        XCTAssertEqual(refusal([header(":status", "200"), header("content-length", "x")]), badLength)
        XCTAssertEqual(refusal([header(":status", "200"), header("content-length", "1"), header("content-length", "2")]), badLength)
    }
}

extension Result {
    fileprivate var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
