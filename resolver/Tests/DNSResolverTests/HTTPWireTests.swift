import XCTest
@testable import DNSResolver

private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var pending: UInt8?
    for scalar in hex.utf8 {
        guard let nibble = UInt8(String(UnicodeScalar(scalar)), radix: 16) else { continue }
        if let high = pending {
            out.append(high << 4 | nibble)
            pending = nil
        } else {
            pending = nibble
        }
    }
    return out
}

/// HPACK is checked against the worked examples of RFC 7541 appendix C, so the decoder never validates its own encoder.
final class HPACKTests: XCTestCase {
    func headers(_ list: [HPACKHeader]) -> [String] { list.map { "\($0.name): \($0.value)" } }

    func testIntegerRepresentationsFromAppendixC1() throws {
        var index = 0
        XCTAssertEqual(try HPACKDecoder.integer([0b01010], &index, prefix: 5), 10)
        index = 0
        XCTAssertEqual(try HPACKDecoder.integer([0b00011111, 0b10011010, 0b00001010], &index, prefix: 5), 1337)
        index = 0
        XCTAssertEqual(try HPACKDecoder.integer([0b00101010], &index, prefix: 8), 42)
        XCTAssertEqual(HPACKEncoder.integer(1337, prefix: 5, flags: 0), [0x1f, 0x9a, 0x0a])
        XCTAssertEqual(HPACKEncoder.integer(10, prefix: 5, flags: 0), [0x0a])
        index = 0
        XCTAssertThrowsError(try HPACKDecoder.integer([0x1f, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01], &index, prefix: 5), "oversized integer") {
            XCTAssertEqual($0 as? HPACKError, .integerOverflow)
        }
        index = 0
        XCTAssertThrowsError(try HPACKDecoder.integer([0x1f, 0x9a], &index, prefix: 5)) { XCTAssertEqual($0 as? HPACKError, .truncated) }
    }

    func testRequestExamplesWithHuffmanCodingKeepDynamicTableAcrossBlocks() throws {
        var decoder = HPACKDecoder()
        XCTAssertEqual(
            headers(try decoder.decode(bytes("828684418cf1e3c2e5f23a6ba0ab90f4ff"))),
            [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com"])
        XCTAssertEqual(decoder.dynamicTableSize, 57)
        XCTAssertEqual(
            headers(try decoder.decode(bytes("828684be5886a8eb10649cbf"))),
            [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com", "cache-control: no-cache"])
        XCTAssertEqual(decoder.dynamicTableSize, 110)
        XCTAssertEqual(
            headers(try decoder.decode(bytes("828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf"))),
            [":method: GET", ":scheme: https", ":path: /index.html", ":authority: www.example.com", "custom-key: custom-value"])
        XCTAssertEqual(decoder.dynamicTableSize, 164)
        XCTAssertEqual(decoder.dynamicEntryCount, 3)
    }

    func testResponseExamplesWithHuffmanCodingEvictFromASmallTable() throws {
        var decoder = HPACKDecoder(maximumTableSize: 256)
        // Appendix C.5/C.6 assume SETTINGS_HEADER_TABLE_SIZE = 256, which is this decoder's configured maximum.
        XCTAssertEqual(
            headers(try decoder.decode(bytes("488264025885aec3771a4b6196d07abe941054d444a8200595040b8166e082a62d1bff6e919d29ad171863c78f0b97c8e9ae82ae43d3"))),
            [":status: 302", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:21 GMT", "location: https://www.example.com"])
        XCTAssertEqual(decoder.dynamicTableSize, 222)
        XCTAssertEqual(
            headers(try decoder.decode(bytes("4883640effc1c0bf"))),
            [":status: 307", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:21 GMT", "location: https://www.example.com"])
        XCTAssertEqual(
            headers(
                try decoder.decode(
                    bytes(
                        "88c16196d07abe941054d444a8200595040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2e6c7b335dfdfcd5b3960d5af27087f3672c1ab270f"
                            + "b5291f9587316065c003ed4ee5b1063d5007"
                    ))),
            [
                ":status: 200", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:22 GMT", "location: https://www.example.com", "content-encoding: gzip",
                "set-cookie: foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"
            ])
        XCTAssertEqual(decoder.dynamicTableSize, 215)
    }

    func testLiteralsWithoutIndexingAndTableSizeRules() throws {
        var decoder = HPACKDecoder()
        // C.2.2 literal without indexing and C.2.3 never indexed leave the table empty.
        let withoutIndexing = try decoder.decode(bytes("040c2f73616d706c652f70617468"))
        XCTAssertEqual(headers(withoutIndexing), [":path: /sample/path"])
        let neverIndexed = try decoder.decode(bytes("100870617373776f726406736563726574"))
        XCTAssertEqual(headers(neverIndexed), ["password: secret"])
        XCTAssertEqual(decoder.dynamicEntryCount, 0)
        XCTAssertThrowsError(try decoder.decode([0x82, 0x3f, 0xe1, 0x1f]), "size update after a field") {
            XCTAssertEqual($0 as? HPACKError, .invalidTableSizeUpdate)
        }
        var small = HPACKDecoder(maximumTableSize: 100)
        XCTAssertThrowsError(try small.decode(bytes("3fe101")), "update above our advertised maximum") {
            XCTAssertEqual($0 as? HPACKError, .invalidTableSizeUpdate)
        }
        XCTAssertThrowsError(try decoder.decode([0x80]), "index zero") { XCTAssertEqual($0 as? HPACKError, .invalidIndex) }
        XCTAssertThrowsError(try decoder.decode([0xff, 0x40]), "index beyond both tables") { XCTAssertEqual($0 as? HPACKError, .invalidIndex) }
        XCTAssertThrowsError(try decoder.decode(HPACKEncoder.literal(name: "Upper", value: "x")), "uppercase name") {
            XCTAssertEqual($0 as? HPACKError, .invalidHeaderName)
        }
        XCTAssertThrowsError(try decoder.decode(HPACKEncoder.literal(name: "a", value: "x") + [0x82, 0x0f]), "truncated literal") {
            XCTAssertEqual($0 as? HPACKError, .truncated)
        }
    }

    func testHuffmanRoundTripAndPaddingRules() throws {
        let all = Array(0...255).map(UInt8.init)
        XCTAssertEqual(try HPACKHuffman.decode(HPACKHuffman.encode(all)[...], maximumLength: 1000), all)
        XCTAssertEqual(try HPACKHuffman.decode(HPACKHuffman.encode(Array("www.example.com".utf8))[...], maximumLength: 100), Array("www.example.com".utf8))
        XCTAssertEqual(HPACKHuffman.encode(Array("www.example.com".utf8)), bytes("f1e3c2e5f23a6ba0ab90f4ff"))
        // Padding that is not all ones, longer than 7 bits, or a whole EOS symbol is a decoding error.
        XCTAssertThrowsError(try HPACKHuffman.decode([0x1f, 0xfe][...], maximumLength: 10), "zero bits in padding") {
            XCTAssertEqual($0 as? HPACKError, .invalidHuffman)
        }
        XCTAssertThrowsError(try HPACKHuffman.decode([0xff, 0xff, 0xff, 0xff][...], maximumLength: 10), "EOS / long padding") {
            XCTAssertEqual($0 as? HPACKError, .invalidHuffman)
        }
        XCTAssertThrowsError(try HPACKHuffman.decode(HPACKHuffman.encode(Array(repeating: 0x61, count: 50))[...], maximumLength: 10)) {
            XCTAssertEqual($0 as? HPACKError, .headerListTooLarge)
        }
    }

    func testHeaderListSizeIsBounded() throws {
        var decoder = HPACKDecoder(maximumHeaderListSize: 200)
        let block = (0..<10).flatMap { HPACKEncoder.literal(name: "x-\($0)", value: String(repeating: "v", count: 30)) }
        XCTAssertThrowsError(try decoder.decode(block)) { XCTAssertEqual($0 as? HPACKError, .headerListTooLarge) }
    }
}

final class HTTPSessionTests: XCTestCase {
    private let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test:8443/dns-query?x=1")!)
    private let dnsBody = queryPacket(id: 0, response: true)

    func testRequestTargetUsesNameAndOmitsDefaultPort() throws {
        XCTAssertEqual(target.authority, "resolver.test:8443")
        XCTAssertEqual(target.pathAndQuery, "/dns-query?x=1")
        let plain = try DoHRequestTarget(url: URL(string: "https://Resolver.Test")!)
        XCTAssertEqual(plain.authority, "resolver.test")
        XCTAssertEqual(plain.pathAndQuery, "/")
        XCTAssertEqual(try DoHRequestTarget(url: URL(string: "https://resolver.test:443/q")!).authority, "resolver.test")
        XCTAssertThrowsError(try DoHRequestTarget(url: URL(string: "http://resolver.test/q")!))
    }

    // MARK: HTTP/2

    private func serverFrames(
        status: String = "200", contentType: String? = "application/dns-message", body: Data? = nil, settings: Bool = true, split: Bool = false
    ) -> [UInt8] {
        var block = HPACKEncoder.literal(nameIndex: 8, value: status)
        if let contentType { block += HPACKEncoder.literal(nameIndex: 31, value: contentType) }
        let payload = body ?? dnsBody
        block += HPACKEncoder.literal(nameIndex: 28, value: String(payload.count))
        var out: [UInt8] = []
        if settings { out += HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded() }
        if split {
            out += HTTP2Frame(type: HTTP2Frame.headers, flags: 0, stream: 1, payload: Array(block.prefix(3))).encoded()
            out += HTTP2Frame(type: HTTP2Frame.continuation, flags: HTTP2Frame.endHeaders, stream: 1, payload: Array(block.dropFirst(3))).encoded()
        } else {
            out += HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1, payload: block).encoded()
        }
        out += HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: 1, payload: Array(payload)).encoded()
        return out
    }
    private func h2() -> HTTP2DoHSession { HTTP2DoHSession(target: target, query: queryPacket(id: 0)) }

    func testHTTP2RequestIsWellFormed() throws {
        var session = h2()
        let output = Array(try session.begin())
        XCTAssertEqual(Array(output.prefix(24)), HTTP2DoHSession.connectionPreface)
        var frames = HTTP2FrameBuffer()
        frames.append(Data(output.dropFirst(24)))
        let settings = try XCTUnwrap(try frames.next())
        let headers = try XCTUnwrap(try frames.next())
        let data = try XCTUnwrap(try frames.next())
        XCTAssertEqual(settings.type, HTTP2Frame.settings)
        XCTAssertEqual(settings.stream, 0)
        XCTAssertEqual(headers.type, HTTP2Frame.headers)
        XCTAssertEqual(headers.stream, 1)
        XCTAssertEqual(headers.flags, HTTP2Frame.endHeaders, "END_HEADERS only: the body follows")
        XCTAssertEqual(data.type, HTTP2Frame.data)
        XCTAssertEqual(data.flags, HTTP2Frame.endStream)
        XCTAssertEqual(data.payload, Array(queryPacket(id: 0)))
        var decoder = HPACKDecoder()
        let decoded = try decoder.decode(headers.payload)
        XCTAssertEqual(decoded.map(\.name), [":method", ":scheme", ":authority", ":path", "accept", "content-type", "content-length"])
        XCTAssertEqual(
            decoded.map(\.value),
            ["POST", "https", "resolver.test:8443", "/dns-query?x=1", "application/dns-message", "application/dns-message", String(queryPacket(id: 0).count)])
        XCTAssertNil(try frames.next())
    }

    func testHTTP2ResponseDeliveredOneByteAtATimeAcknowledgesSettingsAndPing() throws {
        var session = h2()
        _ = try session.begin()
        var stream = serverFrames()
        stream.insert(contentsOf: HTTP2Frame(type: HTTP2Frame.ping, flags: 0, stream: 0, payload: Array(1...8)).encoded(), at: 0)
        stream.insert(contentsOf: HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded(), at: 0)
        var output = Data()
        var response: Data?
        for byte in stream {
            let progress = try session.receive(Data([byte]), endOfStream: false)
            output += progress.output
            if let value = progress.response { response = value }
        }
        XCTAssertEqual(response, dnsBody)
        var frames = HTTP2FrameBuffer()
        frames.append(output)
        let ack = try XCTUnwrap(try frames.next())
        let pong = try XCTUnwrap(try frames.next())
        let second = try XCTUnwrap(try frames.next())
        XCTAssertEqual(ack.type, HTTP2Frame.settings)
        XCTAssertEqual(ack.flags, HTTP2Frame.ack)
        XCTAssertEqual(pong.type, HTTP2Frame.ping)
        XCTAssertEqual(pong.flags, HTTP2Frame.ack)
        XCTAssertEqual(pong.payload, Array(1...8))
        XCTAssertEqual(second.type, HTTP2Frame.settings, "the second SETTINGS is acknowledged as well")
    }

    func testHTTP2HeaderBlockMaySpanContinuationFrames() throws {
        var session = h2()
        _ = try session.begin()
        XCTAssertEqual(try session.receive(Data(serverFrames(split: true)), endOfStream: false).response, dnsBody)
    }

    func testHTTP2PaddedHeadersAndDataAreUnpadded() throws {
        var session = h2()
        _ = try session.begin()
        var block = HPACKEncoder.literal(nameIndex: 8, value: "200")
        block += HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
        var stream = HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded()
        stream += HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders | HTTP2Frame.padded, stream: 1, payload: [3] + block + [0, 0, 0]).encoded()
        stream += HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream | HTTP2Frame.padded, stream: 1, payload: [2] + Array(dnsBody) + [0, 0])
            .encoded()
        XCTAssertEqual(try session.receive(Data(stream), endOfStream: false).response, dnsBody)
    }

    func testHTTP2InformationalResponseIsSkippedAndTrailersAreAccepted() throws {
        var session = h2()
        _ = try session.begin()
        var stream = HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded()
        stream += HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1, payload: HPACKEncoder.literal(nameIndex: 8, value: "103"))
            .encoded()
        var block = HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
        stream += HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1, payload: block).encoded()
        stream += HTTP2Frame(type: HTTP2Frame.data, flags: 0, stream: 1, payload: Array(dnsBody)).encoded()
        block = HPACKEncoder.literal(name: "x-trailer", value: "1")
        stream += HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders | HTTP2Frame.endStream, stream: 1, payload: block).encoded()
        XCTAssertEqual(try session.receive(Data(stream), endOfStream: false).response, dnsBody)
    }

    func testHTTP2HTTPLevelFailuresMapToResolverErrors() throws {
        func run(_ frames: [UInt8]) throws -> Data? {
            var session = h2()
            _ = try session.begin()
            return try session.receive(Data(frames), endOfStream: false).response
        }
        XCTAssertThrowsError(try run(serverFrames(status: "503"))) { XCTAssertEqual($0 as? ResolverError, .httpStatus(503)) }
        XCTAssertThrowsError(try run(serverFrames(status: "302"))) { XCTAssertEqual($0 as? ResolverError, .redirectDenied) }
        XCTAssertThrowsError(try run(serverFrames(contentType: "text/html"))) { XCTAssertEqual($0 as? ResolverError, .contentType) }
        XCTAssertThrowsError(try run(serverFrames(contentType: nil))) { XCTAssertEqual($0 as? ResolverError, .contentType) }
        XCTAssertEqual(try run(serverFrames(contentType: " Application/DNS-Message ")), dnsBody, "media type comparison ignores case and surrounding space")
        var oversized = HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded()
        oversized += HTTP2Frame(
            type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1,
            payload: HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
        ).encoded()
        for _ in 0..<5 { oversized += HTTP2Frame(type: HTTP2Frame.data, flags: 0, stream: 1, payload: Array(repeating: 1, count: 14_000)).encoded() }
        XCTAssertThrowsError(try run(oversized)) { XCTAssertEqual($0 as? ResolverError, .oversizedMessage) }
    }

    func testHTTP2ProtocolViolationsFail() throws {
        func fails(_ label: String, _ frames: [UInt8], endOfStream: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
            var session = h2()
            _ = try! session.begin()
            XCTAssertThrowsError(try session.receive(Data(frames), endOfStream: endOfStream), label, file: file, line: line)
        }
        let settings = HTTP2Frame(type: HTTP2Frame.settings, flags: 0, stream: 0, payload: []).encoded()
        fails("does not start with SETTINGS", HTTP2Frame(type: HTTP2Frame.ping, flags: 0, stream: 0, payload: Array(repeating: 0, count: 8)).encoded())
        fails("SETTINGS acknowledgement first", HTTP2Frame(type: HTTP2Frame.settings, flags: HTTP2Frame.ack, stream: 0, payload: []).encoded())
        fails("DATA before HEADERS", settings + HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: 1, payload: [1, 2, 3]).encoded())
        fails("RST_STREAM", settings + HTTP2Frame(type: HTTP2Frame.resetStream, flags: 0, stream: 1, payload: [0, 0, 0, 8]).encoded())
        fails("GOAWAY with an error", settings + HTTP2Frame(type: HTTP2Frame.goAway, flags: 0, stream: 0, payload: [0, 0, 0, 1, 0, 0, 0, 2]).encoded())
        fails(
            "GOAWAY that did not process our stream",
            settings + HTTP2Frame(type: HTTP2Frame.goAway, flags: 0, stream: 0, payload: [0, 0, 0, 0, 0, 0, 0, 0]).encoded())
        fails("PUSH_PROMISE", settings + HTTP2Frame(type: HTTP2Frame.pushPromise, flags: HTTP2Frame.endHeaders, stream: 1, payload: [0, 0, 0, 2]).encoded())
        fails("HEADERS on another stream", settings + HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 3, payload: []).encoded())
        fails(
            "frame interleaved in a header block",
            settings + HTTP2Frame(type: HTTP2Frame.headers, flags: 0, stream: 1, payload: [0x88]).encoded()
                + HTTP2Frame(type: HTTP2Frame.ping, flags: 0, stream: 0, payload: Array(repeating: 0, count: 8)).encoded())
        fails(
            "CONTINUATION without HEADERS",
            settings + HTTP2Frame(type: HTTP2Frame.continuation, flags: HTTP2Frame.endHeaders, stream: 1, payload: [0x88]).encoded())
        fails("oversized frame", settings + [0x01, 0x00, 0x00, 0, 0, 0, 0, 0, 1])
        fails(
            "bad HPACK",
            settings
                + HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1, payload: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]).encoded())
        fails(
            "no :status",
            settings
                + HTTP2Frame(type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1, payload: HPACKEncoder.literal(name: "x", value: "y")).encoded())
        fails(
            "pseudo-header after a regular field",
            settings
                + HTTP2Frame(
                    type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1,
                    payload: HPACKEncoder.literal(name: "x", value: "y") + HPACKEncoder.literal(nameIndex: 8, value: "200")
                ).encoded())
        fails("closed early", settings, endOfStream: true)
        fails(
            "body shorter than content-length",
            settings
                + HTTP2Frame(
                    type: HTTP2Frame.headers, flags: HTTP2Frame.endHeaders, stream: 1,
                    payload: HPACKEncoder.literal(nameIndex: 8, value: "200") + HPACKEncoder.literal(nameIndex: 31, value: "application/dns-message")
                        + HPACKEncoder.literal(nameIndex: 28, value: "99")
                ).encoded() + HTTP2Frame(type: HTTP2Frame.data, flags: HTTP2Frame.endStream, stream: 1, payload: [1, 2]).encoded())
        var big = h2Session(query: 20_000)
        XCTAssertThrowsError(try big.begin()) { XCTAssertEqual($0 as? ResolverError, .oversizedMessage) }
    }
    private func h2Session(query count: Int) -> HTTP2DoHSession { HTTP2DoHSession(target: target, query: Data(repeating: 0, count: count)) }

    // MARK: HTTP/1.1

    private func http1(_ response: String, body: Data? = nil) -> Data { Data(response.utf8) + (body ?? Data()) }
    private func exchange1(_ chunks: [Data], endOfStream: Bool = false) throws -> Data? {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        _ = try session.begin()
        var result: Data?
        for (index, chunk) in chunks.enumerated() {
            let progress = try session.receive(chunk, endOfStream: endOfStream && index == chunks.count - 1)
            if let response = progress.response { result = response }
        }
        return result
    }

    func testHTTP1RequestCarriesTheNameInHost() throws {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        let request = try session.begin()
        let text = String(decoding: request.prefix(request.count - queryPacket(id: 0).count), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("POST /dns-query?x=1 HTTP/1.1\r\nHost: resolver.test:8443\r\n"), text)
        XCTAssertTrue(text.contains("Content-Type: application/dns-message\r\n"))
        XCTAssertTrue(text.contains("Content-Length: \(queryPacket(id: 0).count)\r\n"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n"))
        XCTAssertEqual(request.suffix(queryPacket(id: 0).count), queryPacket(id: 0))
    }

    func testHTTP1FramingVariants() throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n"
        let fixed = http1(head + "Content-Length: \(dnsBody.count)\r\n\r\n", body: dnsBody)
        XCTAssertEqual(try exchange1([fixed]), dnsBody)
        XCTAssertEqual(try exchange1(fixed.map { Data([$0]) }), dnsBody, "one byte at a time")
        let half = dnsBody.count / 2
        let chunked =
            http1(head + "Transfer-Encoding: chunked\r\n\r\n") + Data("\(String(half, radix: 16));ext=1\r\n".utf8) + dnsBody.prefix(half)
            + Data("\r\n\(String(dnsBody.count - half, radix: 16))\r\n".utf8) + dnsBody.dropFirst(half) + Data("\r\n0\r\nX-Trailer: 1\r\n\r\n".utf8)
        XCTAssertEqual(try exchange1([chunked]), dnsBody)
        XCTAssertEqual(try exchange1(chunked.map { Data([$0]) }), dnsBody)
        XCTAssertEqual(try exchange1([http1(head + "\r\n", body: dnsBody)], endOfStream: true), dnsBody, "close-delimited body")
        let continueFirst = http1("HTTP/1.1 100 Continue\r\n\r\n") + fixed
        XCTAssertEqual(try exchange1([continueFirst]), dnsBody)
    }

    func testHTTP1FailuresMapToResolverErrors() throws {
        let ok = "Content-Type: application/dns-message\r\n"
        XCTAssertThrowsError(try exchange1([http1("HTTP/1.1 503 Service Unavailable\r\n" + ok + "Content-Length: 0\r\n\r\n")])) {
            XCTAssertEqual($0 as? ResolverError, .httpStatus(503))
        }
        XCTAssertThrowsError(try exchange1([http1("HTTP/1.1 301 Moved\r\nLocation: https://elsewhere.test/\r\nContent-Length: 0\r\n\r\n")])) {
            XCTAssertEqual($0 as? ResolverError, .redirectDenied)
        }
        XCTAssertThrowsError(try exchange1([http1("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nhi")])) {
            XCTAssertEqual($0 as? ResolverError, .contentType)
        }
        XCTAssertThrowsError(try exchange1([http1("HTTP/1.1 200 OK\r\n" + ok + "Content-Length: 70000\r\n\r\n")])) {
            XCTAssertEqual($0 as? ResolverError, .oversizedMessage)
        }
        for (label, text) in [
            ("garbage status line", "SMTP 200 OK\r\n\r\n"), ("non-numeric status", "HTTP/1.1 2x0 OK\r\n\r\n"),
            ("conflicting lengths", "HTTP/1.1 200 OK\r\n" + ok + "Content-Length: 4\r\nContent-Length: 5\r\n\r\n"),
            ("length and chunked", "HTTP/1.1 200 OK\r\n" + ok + "Content-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n"),
            ("unsupported coding", "HTTP/1.1 200 OK\r\n" + ok + "Transfer-Encoding: gzip\r\n\r\n"),
            ("negative length", "HTTP/1.1 200 OK\r\n" + ok + "Content-Length: -1\r\n\r\n"),
            ("obsolete line folding", "HTTP/1.1 200 OK\r\n" + ok + " folded: yes\r\nContent-Length: 0\r\n\r\n"),
            ("bad chunk size", "HTTP/1.1 200 OK\r\n" + ok + "Transfer-Encoding: chunked\r\n\r\nzz\r\n"),
            ("protocol switch", "HTTP/1.1 101 Switching Protocols\r\n\r\n")
        ] {
            XCTAssertThrowsError(try exchange1([http1(text)]), label)
        }
        XCTAssertThrowsError(try exchange1([http1("HTTP/1.1 200 OK\r\n" + ok + "Content-Length: 40\r\n\r\nshort")], endOfStream: true), "truncated body")
        XCTAssertThrowsError(try exchange1([Data(repeating: 0x61, count: 20_000)]), "unterminated head")
    }
}
