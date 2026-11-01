import Clocks
import Foundation
import PortsTestSupport
import SharedTestSupport
import Synchronization
import Testing

@testable import DNSResolver

private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
    static let handler = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let handler = Self.handler.withLock { $0 }
        do {
            guard let handler else { throw ResolverError.transport("Missing fixture") }
            let (response, body) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
    static func install(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) { self.handler.withLock { $0 = handler } }
}

/// What the fixture URL protocol saw of one request, for the test body to check (a callback on a URLSession thread must not assert).
private struct ObservedDoHRequest: Sendable {
    var method: String?
    var accept: String?
    var contentType: String?
    var hasBody = false
    var wirePrefix = Data()
}

/// The URLSession path of the DoH transport, on a URL protocol of the test's own: the fixture handler is static, so the suite is
/// serialized. Its deadline and cancel tests are in `+Deadlines`; the loopback TLS tests are `HTTPSDNSTransportIntegrationTests`.
@Suite(.serialized)
struct HTTPSDNSTransportTests {
    private func dohTransport() -> HTTPSDNSTransport {
        HTTPSDNSTransport(configurationForTesting: {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FixtureURLProtocol.self]
            return config
        })
    }
    /// The body of a request, from the body itself or the stream URLSession turns it into; nil when it has none.
    private static func requestBody(_ request: URLRequest) throws -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw ResolverError.invalidQuery }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(count))
            guard result.count <= 65_535 else { throw ResolverError.oversizedMessage }
        }
        return result
    }
    private func endpoint() throws -> ResolverEndpoint {
        try ResolverEndpoint(kind: .https, host: "fixture.invalid", url: URL(string: "https://fixture.invalid/dns-query"))
    }

    @Test("a DoH query is a POST with a zero transaction ID and the answer gets its ID back")
    func dohPostEncodesAZeroIDAndRestoresTheResponseID() async throws {
        let observed = LockedBox(ObservedDoHRequest())
        FixtureURLProtocol.install { request in
            let body = try Self.requestBody(request)
            var seen = ObservedDoHRequest(
                method: request.httpMethod, accept: request.value(forHTTPHeaderField: "Accept"),
                contentType: request.value(forHTTPHeaderField: "Content-Type"), hasBody: body != nil)
            guard var wire = body else {
                observed.value = seen
                throw ResolverError.invalidQuery
            }
            seen.wirePrefix = Data(wire.prefix(2))
            observed.value = seen
            wire[2] = 0x81
            wire[3] = 0x80
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2", headerFields: ["Content-Type": "application/dns-message"])!, wire
            )
        }
        let result = try await dohTransport().exchangeWithEvidence(queryPacket(), endpoint: endpoint(), timeout: 1)
        let seen = observed.value
        #expect(seen.method == "POST")
        #expect(seen.accept == "application/dns-message")
        #expect(seen.contentType == "application/dns-message")
        #expect(seen.hasBody, "the request carries its body")
        #expect(seen.wirePrefix == Data([0, 0]))
        #expect(result.response == queryPacket(response: true))
        #expect(result.attempts.first?.query.prefix(2) == Data([0, 0]))
        #expect(result.attempts.first?.response.prefix(2) == Data([0, 0]))
    }

    @Test(
        "a DoH response with a bad status, the wrong media type or an oversized body is rejected",
        arguments: [
            (status: 503, media: "application/dns-message", oversized: false), (status: 200, media: "text/html", oversized: false),
            (status: 200, media: "application/dns-message", oversized: true)
        ])
    func dohRejectsBadStatusMediaTypeAndOversizedBodies(status: Int, media: String, oversized: Bool) async throws {
        FixtureURLProtocol.install { request in
            let body = oversized ? Data(repeating: 0, count: 65_536) : queryPacket(id: 0, response: true)
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: ["Content-Type": media])!, body)
        }
        let transport = dohTransport()
        let endpoint = try endpoint()
        await #expect(throws: (any Error).self, "Invalid DoH response accepted") {
            try await transport.exchange(queryPacket(), endpoint: endpoint, timeout: 1)
        }
    }
}
