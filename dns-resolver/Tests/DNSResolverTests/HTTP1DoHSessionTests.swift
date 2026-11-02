import Foundation
import Testing

@testable import DNSResolver

struct HTTP1DoHSessionTests {
    let target = try! DoHRequestTarget(url: URL(string: "https://resolver.test:8443/dns-query?x=1")!)
    let dnsBody = queryPacket(id: 0, response: true)

    private func http1(_ response: String, body: Data? = nil) -> Data { Data(response.utf8) + (body ?? Data()) }
    private func exchange(_ chunks: [Data], endOfStream: Bool = false) throws -> Data? {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        _ = try session.begin()
        var result: Data?
        for (index, chunk) in chunks.enumerated() {
            let progress = try session.receive(chunk, endOfStream: endOfStream && index == chunks.count - 1)
            if let response = progress.response { result = response }
        }
        return result
    }

    @Test("the request carries the name in Host")
    func requestCarriesTheNameInHost() throws {
        var session = HTTP1DoHSession(target: target, query: queryPacket(id: 0))
        let request = try session.begin()
        let text = String(decoding: request.prefix(request.count - queryPacket(id: 0).count), as: UTF8.self)
        #expect(text.hasPrefix("POST /dns-query?x=1 HTTP/1.1\r\nHost: resolver.test:8443\r\n"), "\(text)")
        #expect(text.contains("Content-Type: application/dns-message\r\n"))
        #expect(text.contains("Content-Length: \(queryPacket(id: 0).count)\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
        #expect(request.suffix(queryPacket(id: 0).count) == queryPacket(id: 0))
    }

    @Test("a response is read with a fixed length, in chunks, until close and after an informational head")
    func responseFramingVariants() throws {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n"
        let fixed = http1(head + "Content-Length: \(dnsBody.count)\r\n\r\n", body: dnsBody)
        #expect(try exchange([fixed]) == dnsBody)
        #expect(try exchange(fixed.map { Data([$0]) }) == dnsBody, "one byte at a time")
        let half = dnsBody.count / 2
        let chunked =
            http1(head + "Transfer-Encoding: chunked\r\n\r\n") + Data("\(String(half, radix: 16));ext=1\r\n".utf8) + dnsBody.prefix(half)
            + Data("\r\n\(String(dnsBody.count - half, radix: 16))\r\n".utf8) + dnsBody.dropFirst(half) + Data("\r\n0\r\nX-Trailer: 1\r\n\r\n".utf8)
        #expect(try exchange([chunked]) == dnsBody)
        #expect(try exchange(chunked.map { Data([$0]) }) == dnsBody)
        #expect(try exchange([http1(head + "\r\n", body: dnsBody)], endOfStream: true) == dnsBody, "close-delimited body")
        let continueFirst = http1("HTTP/1.1 100 Continue\r\n\r\n") + fixed
        #expect(try exchange([continueFirst]) == dnsBody)
    }

    @Test(
        "an HTTP status, a redirect, a media type and a length map to resolver errors",
        arguments: [
            ("HTTP/1.1 503 Service Unavailable\r\nContent-Type: application/dns-message\r\nContent-Length: 0\r\n\r\n", ResolverError.httpStatus(503)),
            ("HTTP/1.1 301 Moved\r\nLocation: https://elsewhere.test/\r\nContent-Length: 0\r\n\r\n", .redirectDenied),
            ("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nhi", .contentType),
            ("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: 70000\r\n\r\n", .oversizedMessage)
        ])
    func failuresMapToResolverErrors(response: String, expected: ResolverError) {
        #expect(throws: expected) { try exchange([http1(response)]) }
    }

    @Test(
        "a malformed head or framing is refused",
        arguments: [
            ("garbage status line", "SMTP 200 OK\r\n\r\n"),
            ("non-numeric status", "HTTP/1.1 2x0 OK\r\n\r\n"),
            ("conflicting lengths", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: 4\r\nContent-Length: 5\r\n\r\n"),
            ("length and chunked", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n"),
            ("unsupported coding", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nTransfer-Encoding: gzip\r\n\r\n"),
            ("negative length", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: -1\r\n\r\n"),
            ("obsolete line folding", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\n folded: yes\r\nContent-Length: 0\r\n\r\n"),
            ("bad chunk size", "HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n"),
            ("protocol switch", "HTTP/1.1 101 Switching Protocols\r\n\r\n")
        ])
    func malformedResponsesAreRefused(label: String, text: String) {
        #expect(throws: (any Error).self, "\(label)") { try exchange([http1(text)]) }
    }

    @Test("a body shorter than its length and an unterminated head are refused")
    func truncatedBodyAndUnterminatedHeadAreRefused() {
        #expect(throws: (any Error).self, "truncated body") {
            try exchange(
                [http1("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nContent-Length: 40\r\n\r\nshort")], endOfStream: true)
        }
        #expect(throws: (any Error).self, "unterminated head") { try exchange([Data(repeating: 0x61, count: 20_000)]) }
    }
}
