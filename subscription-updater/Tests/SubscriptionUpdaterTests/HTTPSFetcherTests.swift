import Foundation
import HTTPTransport
import PortsTestSupport
import Testing

@testable import SubscriptionUpdater

/// DIP-SUB-01: what an answer from a list host means, on the HTTP port with a scripted transport.
struct HTTPSFetcherTests {
    private let url = URL(string: "https://lists.example.com/list.txt")!
    private let net = ScriptedHTTPTransport()

    /// One row of the status table: the answer's status, whether the request was conditional, and the error it must give (nil: not modified).
    struct StatusRow: Sendable, CustomTestStringConvertible {
        let status: Int
        let conditional: Bool
        let expected: FetchError?
        var testDescription: String { "status \(status), conditional \(conditional)" }
    }

    /// One transport failure and the fetch error it maps onto.
    struct FailureRow: Sendable, CustomTestStringConvertible {
        let failure: HTTPTransportError
        let expected: FetchError
        var testDescription: String { "\(failure)" }
    }

    private func fetch(_ request: FetchRequest? = nil, limits: FetchLimits = FetchLimits()) async throws -> FetchResponse {
        try await HTTPSFetcher(limits: limits, transport: net).fetch(request ?? FetchRequest(url: url))
    }
    private func error(_ request: FetchRequest? = nil, limits: FetchLimits = FetchLimits()) async -> FetchError? {
        do {
            _ = try await fetch(request, limits: limits)
            return nil
        } catch { return error as? FetchError }
    }

    @Test("a content answer carries its body, validators and type")
    func contentCarriesBodyValidatorsAndType() async throws {
        net.on(
            url,
            .response(
                status: 200, headers: ["ETag": "\"v9\"", "Last-Modified": "Wed, 21 Oct 2026 07:28:00 GMT", "Content-Type": "text/plain"], body: Data("a\n".utf8)
            ))
        let response = try await fetch()
        #expect(
            response == .content(Data("a\n".utf8), etag: "\"v9\"", lastModified: "Wed, 21 Oct 2026 07:28:00 GMT", contentType: "text/plain"))
    }

    @Test("validators are sent and a fresh request sends none")
    func validatorsAreSentAndAFreshRequestSendsNone() async throws {
        net.on(url, .response(status: 304))
        _ = try await fetch(FetchRequest(url: url, etag: "\"v1\"", lastModified: "Tue, 20 Oct 2026 00:00:00 GMT"))
        _ = try? await fetch()
        #expect(net.requests[0].headers == ["If-None-Match": "\"v1\"", "If-Modified-Since": "Tue, 20 Oct 2026 00:00:00 GMT"])
        #expect(net.requests[1].headers == [:])
    }

    @Test(
        "a status is accepted as content, as not modified, or refused",
        arguments: [
            StatusRow(status: 304, conditional: true, expected: nil), StatusRow(status: 304, conditional: false, expected: .unexpectedNotModified),
            StatusRow(status: 204, conditional: false, expected: .httpStatus(204)), StatusRow(status: 301, conditional: false, expected: .httpStatus(301)),
            StatusRow(status: 404, conditional: true, expected: .httpStatus(404)), StatusRow(status: 503, conditional: false, expected: .httpStatus(503))
        ])
    func statusIsJudged(row: StatusRow) async {
        let net = ScriptedHTTPTransport()
        net.on(url, .response(status: row.status))
        let request = FetchRequest(url: url, etag: row.conditional ? "\"v1\"" : nil)
        do {
            let response = try await HTTPSFetcher(transport: net).fetch(request)
            #expect(response == .notModified, "status \(row.status)")
            #expect(row.expected == nil, "status \(row.status) must fail")
        } catch { #expect(error as? FetchError == row.expected, "status \(row.status), conditional \(row.conditional)") }
    }

    @Test(
        "a transport failure maps onto a fetch error",
        arguments: [
            FailureRow(failure: .timedOut, expected: .timeout), FailureRow(failure: .cancelled, expected: .cancelled),
            FailureRow(failure: .tooManyRedirects, expected: .tooManyRedirects),
            FailureRow(failure: .bodyTooLarge(limit: 5), expected: .bodyTooLarge(limit: 5)),
            FailureRow(failure: .transport("reset"), expected: .transport("reset")),
            FailureRow(failure: .refusedURL("http://x"), expected: .insecureURL("http://x")),
            FailureRow(failure: .refusedRedirect("http://y"), expected: .redirectDowngrade("http://y"))
        ])
    func transportFailureMapsOntoFetchError(row: FailureRow) async {
        let net = ScriptedHTTPTransport()
        net.on(url, .failure(row.failure))
        await #expect(throws: row.expected, "\(row.failure) must fail") { try await HTTPSFetcher(transport: net).fetch(FetchRequest(url: url)) }
    }

    @Test("the transport is given the list's limits")
    func transportIsGivenTheListLimits() async {
        net.on(url, .response(status: 200, body: Data(count: 50)))
        let big = await error(limits: FetchLimits(maximumBodyBytes: 10))
        #expect(big == .bodyTooLarge(limit: 10))
        let hop = URL(string: "https://lists.example.com/hop")!
        net.on(hop, .redirect(to: hop))
        let loop = await error(FetchRequest(url: hop), limits: FetchLimits(maximumRedirects: 2))
        #expect(loop == .tooManyRedirects)
    }

    @Test("a URL that is not an acceptable list URL is refused on every hop")
    func unacceptableURLsAreRefusedOnEveryHop() async {
        let plain = await error(FetchRequest(url: URL(string: "http://lists.example.com/a")!))
        #expect(plain == .insecureURL("http://lists.example.com/a"))
        let credentials = await error(FetchRequest(url: URL(string: "https://user:pw@lists.example.com/a")!))
        #expect(credentials == .insecureURL("https://user:pw@lists.example.com/a"))
        net.on(url, .redirect(to: URL(string: "https://user:pw@evil.example.com/")!))
        let redirected = await error()
        #expect(redirected == .redirectDowngrade("https://user:pw@evil.example.com/"))
        #expect(net.requests.count == 3, "the transport refused the first two before any exchange and the third at the redirect")
    }

    @Test("the fetcher refuses http directly")
    func fetcherRefusesHTTPDirectly() async {
        let stub = StubNetwork()
        let f = HTTPSFetcher(transport: stub.transport)
        await #expect(throws: FetchError.insecureURL("http://x.example.com/a")) {
            try await f.fetch(FetchRequest(url: URL(string: "http://x.example.com/a")!))
        }
        #expect(stub.seen.allSatisfy { $0.url.scheme != "http" })
    }

    @Test("a list is downloaded only up to the size its parser reads")
    func aListIsDownloadedOnlyUpToTheSizeItsParserReads() {
        #expect(FetchLimits().maximumBodyBytes == ListText.maxBytes)
    }
}
