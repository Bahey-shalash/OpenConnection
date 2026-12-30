import Foundation
import Testing

@testable import DNSResolver

/// The sans-I/O HTTP/2 connection. Its tests are split by topic: this file the multiplexing, flow control and retry marks of the
/// connection, `+FrameDispatch` the refusals of each frame type, and `+OneShot` a whole exchange on a connection of its own.
struct HTTP2DoHConnectionTests {
    let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test/dns-query")!)
    let body = queryPacket(id: 0, response: true)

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

    @Test("streams are odd and increasing and answers may arrive out of order")
    func streamsAreOddAndIncreasingAndAnswersMayArriveOutOfOrder() throws {
        var connection = connection()
        _ = connection.begin()
        var out = Data()
        for tag in 0..<3 { out += try connection.submit(tag: tag, query: queryPacket(id: 0)).output }
        #expect(streamsOpened(out) == [1, 3, 5], "all three are in flight at once, before the server's SETTINGS")
        #expect(connection.outstanding == 3)
        // Answers: stream 5 first, then 1, then 3.
        let progress = try connection.receive(Data(settings() + response(5) + response(1) + response(3)), endOfStream: false)
        #expect(progress.completed.map(\.tag) == [2, 0, 1])
        for outcome in progress.completed { #expect(try outcome.result.get() == body) }
        #expect(connection.isIdle)
    }

    @Test("received data is credited back to the server on the connection")
    func receivedDataIsCreditedBackToTheServerOnTheConnection() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.submit(tag: 0, query: queryPacket(id: 0))
        let progress = try connection.receive(Data(settings() + response(1)), endOfStream: false)
        let updates = frames(progress.output).filter { $0.type == HTTP2Frame.windowUpdate }
        #expect(updates.map(\.stream) == [0], "the stream ended with that frame, so only the connection window needs a credit")
        #expect(updates.first?.payload == [0, 0, 0, UInt8(body.count)])
    }

    @Test("the server's concurrency limit queues exchanges until a stream finishes")
    func serverConcurrencyLimitQueuesExchangesUntilAStreamFinishes() throws {
        var connection = connection()
        _ = connection.begin()
        var out = Data()
        _ = try connection.receive(Data(settings([(3, 2)])), endOfStream: false)
        for tag in 0..<5 { out += try connection.submit(tag: tag, query: queryPacket(id: 0)).output }
        #expect(streamsOpened(out) == [1, 3], "only two streams may be open")
        #expect(connection.unsentTags == [2, 3, 4])
        let next = try connection.receive(Data(response(1)), endOfStream: false)
        #expect(next.completed.map(\.tag) == [0])
        #expect(streamsOpened(next.output) == [5], "a finished stream frees a slot at once")
        #expect(connection.unsentTags == [3, 4])
    }

    @Test("the connection send window blocks until a window update")
    func connectionSendWindowBlocksUntilWindowUpdate() throws {
        var connection = connection()
        _ = connection.begin()
        let big = Data(repeating: 1, count: 16_384)  // the default connection window (65535) fits three of these
        var out = Data()
        for tag in 0..<5 { out += try connection.submit(tag: tag, query: big).output }
        #expect(streamsOpened(out).count == 3)
        #expect(connection.unsentTags == [3, 4])
        let update = HTTP2Frame(type: HTTP2Frame.windowUpdate, flags: 0, stream: 0, payload: [0, 0, 0x80, 0]).encoded()  // +32768
        let progress = try connection.receive(Data(settings() + update), endOfStream: false)
        #expect(streamsOpened(progress.output) == [7, 9])
        #expect(connection.unsentTags.isEmpty)
    }

    @Test("a GOAWAY fails only the unprocessed streams and lets the rest finish")
    func goAwayFailsOnlyUnprocessedStreamsAndLetsTheRestFinish() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<3 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }  // streams 1, 3, 5
        let goAway = HTTP2Frame(type: HTTP2Frame.goAway, flags: 0, stream: 0, payload: [0, 0, 0, 3, 0, 0, 0, 0]).encoded()
        var progress = try connection.receive(Data(settings() + goAway), endOfStream: false)
        #expect(progress.completed.map(\.tag) == [2])
        #expect(progress.completed[0].unprocessed, "stream 5 is above the last-stream ID")
        #expect(connection.isDraining)
        let late = try connection.submit(tag: 9, query: queryPacket(id: 0))
        #expect(late.output.isEmpty && late.completed.isEmpty)
        #expect(connection.unsentTags == [9], "nothing new is started on a draining connection (the pool never offers one)")
        progress = try connection.receive(Data(response(1) + response(3)), endOfStream: false)
        #expect(progress.completed.map(\.tag) == [0, 1])
        #expect(try progress.completed[0].result.get() == body)
    }

    @Test("a refused stream is marked for retry and a reset with an error is not")
    func refusedStreamIsMarkedForRetryAndAResetWithAnErrorIsNot() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }
        var progress = try connection.receive(
            Data(settings() + HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: 3, payload: [0, 0, 0, 7]).encoded()), endOfStream: false)
        #expect(progress.completed.map(\.tag) == [1])
        #expect(progress.completed[0].unprocessed, "REFUSED_STREAM was never processed")
        progress = try connection.receive(
            Data(HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: 1, payload: [0, 0, 0, 2]).encoded()), endOfStream: false)
        #expect(!progress.completed[0].unprocessed, "INTERNAL_ERROR may have been processed")
        guard case .failure(let error) = progress.completed[0].result, case ResolverError.transport = error else {
            Issue.record("a reset is a transport failure")
            return
        }
    }

    @Test("closing the connection fails everything outstanding")
    func closingTheConnectionFailsEverythingOutstanding() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.receive(Data(settings([(3, 1)])), endOfStream: false)
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }
        let progress = try connection.receive(Data(), endOfStream: true)
        #expect(Set(progress.completed.map(\.tag)) == [0, 1])
        #expect(progress.completed.first(where: { $0.tag == 1 })?.unprocessed == true, "never written")
        #expect(connection.isIdle)
    }

    @Test("a cancel resets the stream and a late answer is ignored but keeps header compression in sync")
    func cancelResetsTheStreamAndALateAnswerKeepsHeaderCompressionInSync() throws {
        var connection = connection()
        _ = connection.begin()
        for tag in 0..<2 { _ = try connection.submit(tag: tag, query: queryPacket(id: 0)) }  // streams 1 and 3
        let cancel = connection.cancel(tag: 0)
        let reset = try #require(frames(cancel.output).first)
        #expect(reset.type == HTTP2Frame.resetStream)
        #expect(reset.stream == 1)
        #expect(frames(cancel.output).last?.type == HTTP2Frame.ping, "asks whether the connection still works")
        // The late answer for stream 1 inserts "x-seen: 1" into the HPACK dynamic table (index 62); the answer for stream 3
        // refers to it. If the abandoned block were skipped, decoding stream 3 would fail.
        let late = response(
            1,
            block: HPACKEncoder.literal(nameIndex: 8, value: "200") + [0x40] + HPACKEncoder.string("x-seen") + HPACKEncoder.string("1")
                + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message"))
        let live = response(
            3, block: HPACKEncoder.literal(nameIndex: 8, value: "200") + [0x80 | 62] + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message"))
        let progress = try connection.receive(Data(settings() + late + live), endOfStream: false)
        #expect(progress.completed.map(\.tag) == [1])
        #expect(try progress.completed[0].result.get() == body)
        #expect(!frames(progress.output).contains { $0.type == HTTP2Frame.windowUpdate && $0.stream == 1 }, "no credit for a stream we reset")
    }

    @Test("frames on a stream that was never opened are protocol errors")
    func framesOnAStreamThatWasNeverOpenedAreProtocolErrors() throws {
        var connection = connection()
        _ = connection.begin()
        _ = try connection.submit(tag: 0, query: queryPacket(id: 0))
        #expect(throws: (any Error).self) { try connection.receive(Data(settings() + response(5)), endOfStream: false) }
        var other = self.connection()
        _ = other.begin()
        _ = try other.submit(tag: 0, query: queryPacket(id: 0))
        #expect(throws: (any Error).self, "server-initiated stream IDs are even") {
            try other.receive(Data(settings() + response(2)), endOfStream: false)
        }
    }
}
