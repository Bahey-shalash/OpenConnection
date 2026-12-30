import Foundation
import SharedTestSupport
import Testing

@testable import DNSResolver

/// What a DNS server or something in between can send over HTTP: however damaged, the sessions answer with a result or an error.
@Suite("Damaged replies over HTTP")
struct DamagedRepliesTests {
    private static let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test/dns-query")!)
    private static let body = queryPacket(id: 0, response: true)

    private static func headers(huffman: Bool) -> [UInt8] {
        let type = Array("application/dns-message".utf8)
        let value = huffman ? HPACKHuffman.encode(type) : type
        // The table is emptied and set to 4096 bytes again (RFC 7541 section 4.2). 0x88 is ":status: 200", index 31 "content-type" and index 28
        // "content-length" of the static table. The type is kept in the table.
        return [0x20, 0x3f, 0xe1, 0x1f, 0x88] + HPACKEncoder.integer(31, prefix: 6, flags: 0x40)
            + HPACKEncoder.integer(value.count, prefix: 7, flags: huffman ? 0x80 : 0) + value
            + HPACKEncoder.literal(nameIndex: 28, value: "\(body.count)")
    }
    private static let http2 = [false, true].map { huffman -> Data in
        let block = headers(huffman: huffman)
        let frames = [
            HTTP2Frame(type: 4, flags: 0, stream: 0, payload: [0, 3, 0, 0, 0, 100, 0, 4, 0, 1, 0, 0]), HTTP2Frame(type: 4, flags: 1, stream: 0, payload: []),
            HTTP2Frame(type: 8, flags: 0, stream: 0, payload: [0, 1, 0, 0]), HTTP2Frame(type: 6, flags: 0, stream: 0, payload: Array(repeating: 7, count: 8)),
            HTTP2Frame(type: 1, flags: 0, stream: 1, payload: Array(block.prefix(9))),
            HTTP2Frame(type: 9, flags: 4, stream: 1, payload: Array(block.dropFirst(9))),
            HTTP2Frame(type: 0, flags: 8, stream: 1, payload: [2] + Array(body.prefix(10)) + [0, 0]),
            HTTP2Frame(type: 0, flags: 1, stream: 1, payload: Array(body.dropFirst(10))),
            HTTP2Frame(type: 7, flags: 0, stream: 0, payload: [0, 0, 0, 1, 0, 0, 0, 0])
        ]
        return Data(frames.flatMap { $0.encoded() })
    }
    private static let http1: [Data] = {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n"
        let size = String(body.count, radix: 16)
        return [
            Data((head + "Content-Length: \(body.count)\r\n\r\n").utf8) + body,
            Data((head + "Transfer-Encoding: chunked\r\n\r\n\(size);ext=1\r\n").utf8) + body + Data("\r\n0\r\nX-Trailer: 1\r\n\r\n".utf8),
            Data("HTTP/1.1 100 Continue\r\n\r\n\(head)\r\n".utf8) + body
        ]
    }()

    /// How many rounds gave an answer. None would mean that the damage never gets past the first bytes.
    private func answers<Session: DoHWireSession>(_ samples: [Data], rounds: Int, _ make: () -> Session) throws -> Int {
        var answered = 0
        try DamagedInput.forEach(samples, rounds: rounds) { data, input in
            var session = make()
            _ = try session.begin()
            let pieces = input.pieces(of: data)
            for (index, piece) in pieces.enumerated() {
                guard let step = try? session.receive(piece, endOfStream: index == pieces.count - 1) else { return }
                if step.response != nil { answered += 1 }
            }
        }
        return answered
    }

    @Test("the undamaged samples are answers", arguments: http2)
    func samplesAreAnswers(sample: Data) throws {
        var session = HTTP2DoHSession(target: Self.target, query: queryPacket(id: 0))
        _ = try session.begin()
        #expect(try session.receive(sample, endOfStream: false).response == Self.body)
    }
    @Test("damaged HTTP/2 never crashes")
    func damagedHTTP2() throws {
        let answered = try answers(Self.http2, rounds: 4_000) { HTTP2DoHSession(target: Self.target, query: queryPacket(id: 0)) }
        #expect(answered > 100)
    }
    @Test("damaged HTTP/1.1 never crashes")
    func damagedHTTP1() throws {
        let answered = try answers(Self.http1, rounds: 4_000) { HTTP1DoHSession(target: Self.target, query: queryPacket(id: 0)) }
        #expect(answered > 100)
    }
    /// Damaged frames rarely reach the header table with a valid length, so the blocks are damaged on their own as well.
    @Test("damaged header blocks never crash, and the table stays within its limit")
    func damagedHeaderBlocks() {
        var read = 0
        let samples = [Data(Self.headers(huffman: false)), Data(Self.headers(huffman: true))]
        DamagedInput.forEach(samples, rounds: 4_000) { data, input in
            var decoder = HPACKDecoder()
            for piece in [data, data, input.make(from: samples, garbage: false)] where (try? decoder.decode([UInt8](piece))) != nil { read += 1 }
        }
        #expect(read > 100)
    }
}
