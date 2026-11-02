import Foundation
import Testing

@testable import DNSResolver

// A whole exchange on a connection of its own (`HTTP2DoHSession`, a test double): the request, a response in pieces, and the failures.

private func wire(_ type: UInt8, _ payload: [UInt8] = [], flags: UInt8 = 0, stream: UInt32 = 0) -> [UInt8] {
    HTTP2Frame(type: type, flags: flags, stream: stream, payload: payload).encoded()
}
private var serverSettings: [UInt8] { wire(HTTP2Frame.settings) }
private let acceptedHead = HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")

/// One row of the protocol violations: the bytes a server sends and whether it then closes the stream.
struct HTTP2DoHViolation: Sendable, CustomTestStringConvertible {
    let label: String
    let frames: [UInt8]
    var endOfStream = false
    var testDescription: String { label }
}

extension HTTP2DoHConnectionTests {
    private var wireTarget: DoHRequestTarget { try! DoHRequestTarget(url: URL(string: "https://resolver.test:8443/dns-query?x=1")!) }

    private func serverFrames(
        status: String = "200", contentType: String? = "application/dns-message", body: Data? = nil, settings: Bool = true, split: Bool = false
    ) -> [UInt8] {
        var block = HPACKEncoder.literal(nameIndex: 8, value: status)
        if let contentType { block += HPACKEncoder.literal(nameIndex: 31, value: contentType) }
        let payload = body ?? self.body
        block += HPACKEncoder.literal(nameIndex: 28, value: String(payload.count))
        var out: [UInt8] = []
        if settings { out += serverSettings }
        if split {
            out += wire(HTTP2Frame.headers, Array(block.prefix(3)), stream: 1)
            out += wire(HTTP2Frame.continuation, Array(block.dropFirst(3)), flags: HTTP2Frame.endHeaders, stream: 1)
        } else {
            out += wire(HTTP2Frame.headers, block, flags: HTTP2Frame.endHeaders, stream: 1)
        }
        out += wire(HTTP2Frame.data, Array(payload), flags: HTTP2Frame.endStream, stream: 1)
        return out
    }
    private func session() -> HTTP2DoHSession { HTTP2DoHSession(target: wireTarget, query: queryPacket(id: 0)) }
    private func response(to frames: [UInt8]) throws -> Data? {
        var session = session()
        _ = try session.begin()
        return try session.receive(Data(frames), endOfStream: false).response
    }

    @Test("the request is well formed")
    func requestIsWellFormed() throws {
        var session = session()
        let output = Array(try session.begin())
        #expect(Array(output.prefix(24)) == HTTP2DoHSession.connectionPreface)
        var frames = HTTP2FrameBuffer()
        frames.append(Data(output.dropFirst(24)))
        let settings = try #require(try frames.next())
        let headers = try #require(try frames.next())
        let data = try #require(try frames.next())
        #expect(settings.type == HTTP2Frame.settings)
        #expect(settings.stream == 0)
        #expect(headers.type == HTTP2Frame.headers)
        #expect(headers.stream == 1)
        #expect(headers.flags == HTTP2Frame.endHeaders, "END_HEADERS only: the body follows")
        #expect(data.type == HTTP2Frame.data)
        #expect(data.flags == HTTP2Frame.endStream)
        #expect(data.payload == Array(queryPacket(id: 0)))
        var decoder = HPACKDecoder()
        let decoded = try decoder.decode(headers.payload)
        #expect(decoded.map(\.name) == [":method", ":scheme", ":authority", ":path", "accept", "content-type", "content-length"])
        #expect(
            decoded.map(\.value)
                == [
                    "POST", "https", "resolver.test:8443", "/dns-query?x=1", "application/dns-message", "application/dns-message",
                    String(queryPacket(id: 0).count)
                ])
        #expect(try frames.next() == nil)
    }

    @Test("a response delivered one byte at a time acknowledges the settings and the ping")
    func responseOneByteAtATimeAcknowledgesSettingsAndPing() throws {
        var session = session()
        _ = try session.begin()
        var stream = serverFrames()
        stream.insert(contentsOf: wire(HTTP2Frame.ping, Array(1...8)), at: 0)
        stream.insert(contentsOf: serverSettings, at: 0)
        var output = Data()
        var response: Data?
        for byte in stream {
            let progress = try session.receive(Data([byte]), endOfStream: false)
            output += progress.output
            if let value = progress.response { response = value }
        }
        #expect(response == body)
        var frames = HTTP2FrameBuffer()
        frames.append(output)
        let ack = try #require(try frames.next())
        let pong = try #require(try frames.next())
        let second = try #require(try frames.next())
        #expect(ack.type == HTTP2Frame.settings)
        #expect(ack.flags == HTTP2Frame.ack)
        #expect(pong.type == HTTP2Frame.ping)
        #expect(pong.flags == HTTP2Frame.ack)
        #expect(pong.payload == Array(1...8))
        #expect(second.type == HTTP2Frame.settings, "the second SETTINGS is acknowledged as well")
    }

    @Test("a header block may span CONTINUATION frames")
    func headerBlockMaySpanContinuationFrames() throws {
        var session = session()
        _ = try session.begin()
        #expect(try session.receive(Data(serverFrames(split: true)), endOfStream: false).response == body)
    }

    @Test("padded headers and data are unpadded")
    func paddedHeadersAndDataAreUnpadded() throws {
        var session = session()
        _ = try session.begin()
        var stream = serverSettings
        stream += wire(HTTP2Frame.headers, [3] + acceptedHead + [0, 0, 0], flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1)
        stream += wire(HTTP2Frame.data, [2] + Array(body) + [0, 0], flags: HTTP2Frame.endStream | HTTP2Frame.padded, stream: 1)
        #expect(try session.receive(Data(stream), endOfStream: false).response == body)
    }

    @Test("an informational response is skipped and trailers are accepted")
    func informationalResponseIsSkippedAndTrailersAreAccepted() throws {
        var session = session()
        _ = try session.begin()
        var stream = serverSettings
        stream += wire(HTTP2Frame.headers, HPACKEncoder.literal(nameIndex: 8, value: "103"), flags: HTTP2Frame.endHeaders, stream: 1)
        stream += wire(HTTP2Frame.headers, acceptedHead, flags: HTTP2Frame.endHeaders, stream: 1)
        stream += wire(HTTP2Frame.data, Array(body), stream: 1)
        stream += wire(
            HTTP2Frame.headers, HPACKEncoder.literal(name: "x-trailer", value: "1"), flags: HTTP2Frame.endHeaders | HTTP2Frame.endStream, stream: 1)
        #expect(try session.receive(Data(stream), endOfStream: false).response == body)
    }

    @Test("an HTTP-level failure maps to a resolver error and the media type is compared loosely")
    func httpLevelFailuresMapToResolverErrors() throws {
        #expect(throws: ResolverError.httpStatus(503)) { try response(to: serverFrames(status: "503")) }
        #expect(throws: ResolverError.redirectDenied) { try response(to: serverFrames(status: "302")) }
        #expect(throws: ResolverError.contentType) { try response(to: serverFrames(contentType: "text/html")) }
        #expect(throws: ResolverError.contentType) { try response(to: serverFrames(contentType: nil)) }
        #expect(try response(to: serverFrames(contentType: " Application/DNS-Message ")) == body, "media type comparison ignores case and surrounding space")
        var oversized = serverSettings + wire(HTTP2Frame.headers, acceptedHead, flags: HTTP2Frame.endHeaders, stream: 1)
        for _ in 0..<5 { oversized += wire(HTTP2Frame.data, Array(repeating: 1, count: 14_000), stream: 1) }
        #expect(throws: ResolverError.oversizedMessage) { try response(to: oversized) }
    }

    @Test(
        "a protocol violation fails the exchange",
        arguments: [
            HTTP2DoHViolation(label: "does not start with SETTINGS", frames: wire(HTTP2Frame.ping, Array(repeating: 0, count: 8))),
            HTTP2DoHViolation(label: "SETTINGS acknowledgement first", frames: wire(HTTP2Frame.settings, flags: HTTP2Frame.ack)),
            HTTP2DoHViolation(label: "DATA before HEADERS", frames: serverSettings + wire(HTTP2Frame.data, [1, 2, 3], flags: HTTP2Frame.endStream, stream: 1)),
            HTTP2DoHViolation(label: "RST_STREAM", frames: serverSettings + wire(HTTP2Frame.resetStream, [0, 0, 0, 8], stream: 1)),
            HTTP2DoHViolation(label: "GOAWAY with an error", frames: serverSettings + wire(HTTP2Frame.goAway, [0, 0, 0, 1, 0, 0, 0, 2])),
            HTTP2DoHViolation(
                label: "GOAWAY that did not process our stream", frames: serverSettings + wire(HTTP2Frame.goAway, [0, 0, 0, 0, 0, 0, 0, 0])),
            HTTP2DoHViolation(
                label: "PUSH_PROMISE", frames: serverSettings + wire(HTTP2Frame.pushPromise, [0, 0, 0, 2], flags: HTTP2Frame.endHeaders, stream: 1)),
            HTTP2DoHViolation(label: "HEADERS on another stream", frames: serverSettings + wire(HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 3)),
            HTTP2DoHViolation(
                label: "frame interleaved in a header block",
                frames: serverSettings + wire(HTTP2Frame.headers, [0x88], stream: 1) + wire(HTTP2Frame.ping, Array(repeating: 0, count: 8))),
            HTTP2DoHViolation(
                label: "CONTINUATION without HEADERS",
                frames: serverSettings + wire(HTTP2Frame.continuation, [0x88], flags: HTTP2Frame.endHeaders, stream: 1)),
            HTTP2DoHViolation(label: "oversized frame", frames: serverSettings + [0x01, 0x00, 0x00, 0, 0, 0, 0, 0, 1]),
            HTTP2DoHViolation(
                label: "bad HPACK",
                frames: serverSettings
                    + wire(HTTP2Frame.headers, [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff], flags: HTTP2Frame.endHeaders, stream: 1)),
            HTTP2DoHViolation(
                label: "no :status",
                frames: serverSettings + wire(HTTP2Frame.headers, HPACKEncoder.literal(name: "x", value: "y"), flags: HTTP2Frame.endHeaders, stream: 1)),
            HTTP2DoHViolation(
                label: "pseudo-header after a regular field",
                frames: serverSettings
                    + wire(
                        HTTP2Frame.headers, HPACKEncoder.literal(name: "x", value: "y") + HPACKEncoder.literal(nameIndex: 8, value: "200"),
                        flags: HTTP2Frame.endHeaders, stream: 1)),
            HTTP2DoHViolation(label: "closed early", frames: serverSettings, endOfStream: true),
            HTTP2DoHViolation(
                label: "body shorter than content-length",
                frames: serverSettings
                    + wire(
                        HTTP2Frame.headers, acceptedHead + HPACKEncoder.literal(nameIndex: 28, value: "99"), flags: HTTP2Frame.endHeaders, stream: 1)
                    + wire(HTTP2Frame.data, [1, 2], flags: HTTP2Frame.endStream, stream: 1))
        ])
    func protocolViolationFailsTheExchange(violation: HTTP2DoHViolation) throws {
        var session = session()
        _ = try session.begin()
        #expect(throws: (any Error).self, "\(violation.label)") { try session.receive(Data(violation.frames), endOfStream: violation.endOfStream) }
    }

    @Test("a query over the HTTP/2 limit is refused before anything is sent")
    func oversizedQueryIsRefused() {
        var big = HTTP2DoHSession(target: wireTarget, query: Data(repeating: 0, count: 20_000))
        #expect(throws: ResolverError.oversizedMessage) { try big.begin() }
    }
}
