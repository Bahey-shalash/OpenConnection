import Foundation
import Testing

@testable import DNSResolver

// SRP-RES-02: what `HTTP2DoHConnection` does with each frame type, one row per rule, so that the per-frame methods keep the exact
// refusals (and the exact text of each) of the single dispatch they came from.

private func frame(_ type: UInt8, _ payload: [UInt8] = [], flags: UInt8 = 0, stream: UInt32 = 0) -> [UInt8] {
    HTTP2Frame(type: type, flags: flags, stream: stream, payload: payload).encoded()
}
private var ready: [UInt8] { frame(HTTP2Frame.settings) }
private func setting(_ identifier: UInt16, _ value: UInt32) -> [UInt8] {
    [UInt8(identifier >> 8), UInt8(identifier & 0xff), UInt8(value >> 24), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
}

/// One row of a refusal table: the text the connection fails with and the bytes that make it fail.
struct HTTP2FrameRefusal: Sendable, CustomTestStringConvertible {
    let text: String
    let frames: [UInt8]
    init(_ text: String, _ frames: [UInt8]) {
        self.text = text
        self.frames = frames
    }
    var testDescription: String { text }
}

private let frameRefusals: [HTTP2FrameRefusal] = [
    HTTP2FrameRefusal("server did not start with SETTINGS", frame(HTTP2Frame.ping, Array(repeating: 0, count: 8))),
    HTTP2FrameRefusal("SETTINGS on a stream", frame(HTTP2Frame.settings, stream: 1)),
    HTTP2FrameRefusal("SETTINGS acknowledgement with payload", ready + frame(HTTP2Frame.settings, [1], flags: HTTP2Frame.ack)),
    HTTP2FrameRefusal("malformed SETTINGS", frame(HTTP2Frame.settings, [0, 3, 0, 0, 0])),
    HTTP2FrameRefusal("invalid initial window size", frame(HTTP2Frame.settings, setting(4, 0x8000_0000))),
    HTTP2FrameRefusal("malformed PING", ready + frame(HTTP2Frame.ping, Array(repeating: 0, count: 7))),
    HTTP2FrameRefusal("malformed PING", ready + frame(HTTP2Frame.ping, Array(repeating: 0, count: 8), stream: 1)),
    HTTP2FrameRefusal("malformed WINDOW_UPDATE", ready + frame(HTTP2Frame.windowUpdate, [0, 0, 1])),
    HTTP2FrameRefusal("zero WINDOW_UPDATE", ready + frame(HTTP2Frame.windowUpdate, [0x80, 0, 0, 0])),
    HTTP2FrameRefusal("flow-control window overflow", ready + frame(HTTP2Frame.windowUpdate, [0x7f, 0xff, 0xff, 0xff])),
    HTTP2FrameRefusal("malformed PRIORITY", ready + frame(HTTP2Frame.priority, [0, 0, 0, 0], stream: 1)),
    HTTP2FrameRefusal("malformed PRIORITY", ready + frame(HTTP2Frame.priority, [0, 0, 0, 0, 1], stream: 0)),
    HTTP2FrameRefusal("malformed GOAWAY", ready + frame(HTTP2Frame.goAway, [0, 0, 0, 0, 0, 0, 0])),
    HTTP2FrameRefusal("malformed GOAWAY", ready + frame(HTTP2Frame.goAway, [0, 0, 0, 0, 0, 0, 0, 0], stream: 1)),
    HTTP2FrameRefusal("malformed RST_STREAM", ready + frame(HTTP2Frame.resetStream, [0, 0, 0], stream: 1)),
    HTTP2FrameRefusal("malformed RST_STREAM", ready + frame(HTTP2Frame.resetStream, [0, 0, 0, 0], stream: 0)),
    HTTP2FrameRefusal("unexpected PUSH_PROMISE", ready + frame(HTTP2Frame.pushPromise, [0, 0, 0, 2], flags: HTTP2Frame.endHeaders, stream: 1))
]

private let headerAndDataRefusals: [HTTP2FrameRefusal] = [
    HTTP2FrameRefusal("HEADERS on an unexpected stream", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders, stream: 2)),
    HTTP2FrameRefusal("HEADERS on an unexpected stream", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders, stream: 5)),
    HTTP2FrameRefusal("malformed HEADERS", ready + frame(HTTP2Frame.headers, [], flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1)),
    HTTP2FrameRefusal("malformed HEADERS", ready + frame(HTTP2Frame.headers, [0, 0, 0], flags: HTTP2Frame.endHeaders | HTTP2Frame.priorityFlag, stream: 1)),
    HTTP2FrameRefusal(
        "padding exceeds HEADERS payload", ready + frame(HTTP2Frame.headers, [9, 0x88], flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1)),
    HTTP2FrameRefusal("unexpected CONTINUATION", ready + frame(HTTP2Frame.continuation, [0x88], flags: HTTP2Frame.endHeaders, stream: 1)),
    HTTP2FrameRefusal(
        "header block interrupted",
        ready + frame(HTTP2Frame.headers, [0x88], stream: 1) + frame(HTTP2Frame.continuation, [0x88], stream: 3)
    ),
    HTTP2FrameRefusal(
        "header block too large",
        ready + frame(HTTP2Frame.headers, [0x88], stream: 1) + frame(HTTP2Frame.continuation, Array(repeating: 0x88, count: 16_384), stream: 1)
    ),
    HTTP2FrameRefusal("DATA on an unexpected stream", ready + frame(HTTP2Frame.data, [1], stream: 2)),
    HTTP2FrameRefusal("malformed DATA", ready + frame(HTTP2Frame.data, [], flags: HTTP2Frame.padded, stream: 1)),
    HTTP2FrameRefusal("padding exceeds DATA payload", ready + frame(HTTP2Frame.data, [5, 1, 2], flags: HTTP2Frame.padded, stream: 1))
]

extension HTTP2DoHConnectionTests {
    /// A connection with one query (tag 7) on stream 1 whose server settings have not arrived yet.
    private func connectionWithOneQuery() throws -> HTTP2DoHConnection {
        var connection = HTTP2DoHConnection(target: target)
        _ = connection.begin()
        _ = try connection.submit(tag: 7, query: queryPacket(id: 0))
        return connection
    }
    private func refusal(_ frames: [UInt8]) throws -> ResolverError? {
        var connection = try connectionWithOneQuery()
        do { _ = try connection.receive(Data(frames), endOfStream: false) } catch { return error as? ResolverError }
        return nil
    }

    @Test(
        "a frame of any type is refused in its malformed forms with its own text",
        arguments: frameRefusals)
    func frameTypeRefusesItsMalformedForms(row: HTTP2FrameRefusal) throws {
        #expect(try refusal(row.frames) == .transport("HTTP/2 " + row.text), "\(row.text)")
    }

    @Test(
        "HEADERS, CONTINUATION and DATA are refused in their malformed forms with their own text",
        arguments: headerAndDataRefusals)
    func headersContinuationAndDataRefuseTheirMalformedForms(row: HTTP2FrameRefusal) throws {
        #expect(try refusal(row.frames) == .transport("HTTP/2 " + row.text), "\(row.text)")
    }

    @Test("the server settings set the stream limit and the stream window")
    func serverSettingsSetTheStreamLimitAndTheStreamWindow() throws {
        var limited = HTTP2DoHConnection(target: target)
        _ = limited.begin()
        _ = try limited.receive(Data(frame(HTTP2Frame.settings, setting(3, 1))), endOfStream: false)
        _ = try limited.submit(tag: 1, query: queryPacket(id: 0))
        _ = try limited.submit(tag: 2, query: queryPacket(id: 0))
        #expect(limited.unsentTags == [2], "one concurrent stream: the second query waits")

        var narrow = HTTP2DoHConnection(target: target)
        _ = narrow.begin()
        _ = try narrow.receive(Data(frame(HTTP2Frame.settings, setting(4, 10))), endOfStream: false)
        let refused = try narrow.submit(tag: 3, query: queryPacket(id: 0))
        #expect(refused.completed.count == 1)
        #expect(refused.completed.first?.result.failure as? ResolverError == .transport("HTTP/2 request exceeds the server's stream window"))
        #expect(refused.completed.first?.unprocessed == false)
    }

    @Test("a GOAWAY and a reset report their code and whether the server processed the stream")
    func goAwayAndResetReportTheirCodeAndWhetherTheServerProcessedTheStream() throws {
        var goAway = try connectionWithOneQuery()
        _ = try goAway.submit(tag: 8, query: queryPacket(id: 0))
        let ended = try goAway.receive(Data(ready + frame(HTTP2Frame.goAway, [0, 0, 0, 1, 0, 0, 0, 2])), endOfStream: false)
        #expect(goAway.isDraining)
        #expect(ended.completed.map(\.tag) == [7, 8], "a GOAWAY with an error code ends every stream")
        #expect(ended.completed.map(\.unprocessed) == [false, true], "only the stream above the last-stream ID was not processed")
        #expect(ended.completed.first?.result.failure as? ResolverError == .transport("HTTP/2 server closed the connection (GOAWAY 2)"))

        var refused = try connectionWithOneQuery()
        let reset = try refused.receive(Data(ready + frame(HTTP2Frame.resetStream, [0, 0, 0, 7], stream: 1)), endOfStream: false)
        #expect(reset.completed.first?.result.failure as? ResolverError == .transport("HTTP/2 stream reset (code 7)"))
        #expect(reset.completed.first?.unprocessed == true, "REFUSED_STREAM is safe to repeat")
        var other = try connectionWithOneQuery()
        let cancelled = try other.receive(Data(ready + frame(HTTP2Frame.resetStream, [0, 0, 0, 8], stream: 1)), endOfStream: false)
        #expect(cancelled.completed.first?.result.failure as? ResolverError == .transport("HTTP/2 stream reset (code 8)"))
        #expect(cancelled.completed.first?.unprocessed == false)
    }

    @Test("padded data is credited in full to the connection and the stream")
    func paddedDataIsCreditedInFullToTheConnectionAndTheStream() throws {
        var connection = try connectionWithOneQuery()
        let block = HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
        let step = try connection.receive(
            Data(
                ready + frame(HTTP2Frame.headers, block, flags: HTTP2Frame.endHeaders, stream: 1)
                    + frame(HTTP2Frame.data, [3, 1, 2, 0, 0, 0], flags: HTTP2Frame.padded, stream: 1)),
            endOfStream: false)
        var buffer = HTTP2FrameBuffer()
        buffer.append(step.output)
        var updates: [(stream: UInt32, credit: UInt32)] = []
        while let next = try buffer.next() {
            if next.type == HTTP2Frame.windowUpdate { updates.append((next.stream, next.payload.reduce(0) { $0 << 8 | UInt32($1) })) }
        }
        #expect(updates.map(\.stream) == [0, 1], "padding is credited too, to the connection and to the open stream")
        #expect(updates.map(\.credit) == [6, 6])
    }
}

extension Result {
    fileprivate var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
