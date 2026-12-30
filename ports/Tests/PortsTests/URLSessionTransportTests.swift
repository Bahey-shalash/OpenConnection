import Foundation
import HTTPTransport
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import HTTPTransport

/// `.serialized` because `StubProtocol.routes` is one table for the whole process.
@Suite(.serialized)
struct URLSessionTransportTests {
    private let base = URL(string: "https://lists.example.test/files")!
    private let outside = URL(string: "https://elsewhere.example.test/x")!
    private let scratch = ScratchFolder("ports-http")

    @Test("the URLSession transport meets the HTTP transport contract")
    func meetsTheHTTPTransportContract() async throws {
        StubProtocol.routes = [
            "/files/ok": .init(status: 200, headers: ["X-Test": "1"], body: Data("hello".utf8)),
            "/files/big": .init(status: 200, body: Data(repeating: 7, count: 1_000)),
            "/files/hop": .init(status: 302, headers: ["Location": base.appendingPathComponent("ok").absoluteString]),
            "/files/away": .init(status: 302, headers: ["Location": outside.absoluteString]),
            "/files/notfound": .init(status: 404)
        ]
        let transport = URLSessionTransport(userAgent: "PortsTests/1") { $0.protocolClasses = [StubProtocol.self] }
        try await HTTPTransportContract.verify(transport, base: base, outside: outside, scratch: try scratch.directory())
    }

    /// A request cancelled as it starts can end before its caller waits for the result. That result was dropped, and the caller waited for ever.
    @Test("a result that arrives before the caller waits for it is returned, not lost")
    func resultThatArrivesFirstIsReturned() async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: base)
        task.cancel()
        let collector = Collector(limits: TransportLimits(maximumBodyBytes: 1), sink: MemorySink())
        collector.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        let result = await withCheckedContinuation { continuation in
            collector.start(task, continuation)
            // Ends the wait with another error if the first result was lost, so that this test fails instead of hanging.
            collector.urlSession(session, task: task, didCompleteWithError: URLError(.timedOut))
        }
        #expect(throws: HTTPTransportError.cancelled) { try result.get() }
    }
}

/// Answers by path, so the live adapter's redirect and size handling run without a network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Route: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
    }

    nonisolated(unsafe) static var routes: [String: Route] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let route = Self.routes[url.path] else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        var headers = route.headers
        headers["Content-Length"] = "\(route.body.count)"
        let response = HTTPURLResponse(url: url, statusCode: route.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        if (300..<400).contains(route.status), let location = route.headers["Location"], let target = URL(string: location) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: route.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
