import HTTPTransport
import PortsTestSupport
import XCTest

@testable import SubscriptionUpdater

/// DIP-SUB-01: what an answer from a list host means, on the HTTP port with a scripted transport.
final class HTTPSFetcherTests: XCTestCase {
    private let url = URL(string: "https://lists.example.com/list.txt")!
    private let net = ScriptedHTTPTransport()

    private func fetch(_ request: FetchRequest? = nil, limits: FetchLimits = FetchLimits()) async throws -> FetchResponse {
        try await HTTPSFetcher(limits: limits, transport: net).fetch(request ?? FetchRequest(url: url))
    }
    private func error(_ request: FetchRequest? = nil, limits: FetchLimits = FetchLimits()) async -> FetchError? {
        do {
            _ = try await fetch(request, limits: limits)
            return nil
        } catch { return error as? FetchError }
    }

    func testContentCarriesBodyValidatorsAndType() async throws {
        net.on(
            url,
            .response(
                status: 200, headers: ["ETag": "\"v9\"", "Last-Modified": "Wed, 21 Oct 2026 07:28:00 GMT", "Content-Type": "text/plain"], body: Data("a\n".utf8)
            ))
        let response = try await fetch()
        XCTAssertEqual(
            response, .content(Data("a\n".utf8), etag: "\"v9\"", lastModified: "Wed, 21 Oct 2026 07:28:00 GMT", contentType: "text/plain"))
    }

    func testValidatorsAreSentAndAFreshRequestSendsNone() async throws {
        net.on(url, .response(status: 304))
        _ = try await fetch(FetchRequest(url: url, etag: "\"v1\"", lastModified: "Tue, 20 Oct 2026 00:00:00 GMT"))
        _ = try? await fetch()
        XCTAssertEqual(net.requests[0].headers, ["If-None-Match": "\"v1\"", "If-Modified-Since": "Tue, 20 Oct 2026 00:00:00 GMT"])
        XCTAssertEqual(net.requests[1].headers, [:])
    }

    func testStatusTable() async {
        let rows: [(status: Int, conditional: Bool, expected: FetchError?)] = [
            (304, true, nil), (304, false, .unexpectedNotModified), (204, false, .httpStatus(204)), (301, false, .httpStatus(301)),
            (404, true, .httpStatus(404)), (503, false, .httpStatus(503))
        ]
        for row in rows {
            let net = ScriptedHTTPTransport()
            net.on(url, .response(status: row.status))
            let request = FetchRequest(url: url, etag: row.conditional ? "\"v1\"" : nil)
            do {
                let response = try await HTTPSFetcher(transport: net).fetch(request)
                XCTAssertEqual(response, .notModified, "status \(row.status)")
                XCTAssertNil(row.expected, "status \(row.status) must fail")
            } catch { XCTAssertEqual(error as? FetchError, row.expected, "status \(row.status), conditional \(row.conditional)") }
        }
    }

    func testTransportFailuresMapOntoFetchErrors() async {
        let rows: [(HTTPTransportError, FetchError)] = [
            (.timedOut, .timeout), (.cancelled, .cancelled), (.tooManyRedirects, .tooManyRedirects),
            (.bodyTooLarge(limit: 5), .bodyTooLarge(limit: 5)), (.transport("reset"), .transport("reset")),
            (.refusedURL("http://x"), .insecureURL("http://x")), (.refusedRedirect("http://y"), .redirectDowngrade("http://y"))
        ]
        for (failure, expected) in rows {
            let net = ScriptedHTTPTransport()
            net.on(url, .failure(failure))
            do {
                _ = try await HTTPSFetcher(transport: net).fetch(FetchRequest(url: url))
                XCTFail("\(failure) must fail")
            } catch { XCTAssertEqual(error as? FetchError, expected) }
        }
    }

    func testTheTransportIsGivenTheListLimits() async {
        net.on(url, .response(status: 200, body: Data(count: 50)))
        let big = await error(limits: FetchLimits(maximumBodyBytes: 10))
        XCTAssertEqual(big, .bodyTooLarge(limit: 10))
        let hop = URL(string: "https://lists.example.com/hop")!
        net.on(hop, .redirect(to: hop))
        let loop = await error(FetchRequest(url: hop), limits: FetchLimits(maximumRedirects: 2))
        XCTAssertEqual(loop, .tooManyRedirects)
    }

    func testURLsThatAreNotAcceptableListURLsAreRefusedOnEveryHop() async {
        let plain = await error(FetchRequest(url: URL(string: "http://lists.example.com/a")!))
        XCTAssertEqual(plain, .insecureURL("http://lists.example.com/a"))
        let credentials = await error(FetchRequest(url: URL(string: "https://user:pw@lists.example.com/a")!))
        XCTAssertEqual(credentials, .insecureURL("https://user:pw@lists.example.com/a"))
        net.on(url, .redirect(to: URL(string: "https://user:pw@evil.example.com/")!))
        let redirected = await error()
        XCTAssertEqual(redirected, .redirectDowngrade("https://user:pw@evil.example.com/"))
        XCTAssertEqual(net.requests.count, 3, "the transport refused the first two before any exchange and the third at the redirect")
    }
}
