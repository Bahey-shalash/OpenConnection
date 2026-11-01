import CryptoKit
import Foundation
import HTTPTransport
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// DIP-UPD-02: what an answer means is decided by `HTTPSClient` and `ResponsePolicy`; the transport is a script.
struct HTTPSClientTests {
    private let feed = URL(string: "https://updates.example.org/appcast.json")!
    private let archive = URL(string: "https://updates.example.org/OpenConnection-2.0.zip")!
    private let net = ScriptedHTTPTransport()
    private let scratch = ScratchFolder("updater-client")

    /// One transport failure and the check on the error the client turns it into.
    struct Failure: Sendable, CustomTestStringConvertible {
        let transport: HTTPTransportError
        let matches: @Sendable (Error?) -> Bool
        var testDescription: String { "\(transport)" }
    }

    private func destination() throws -> URL { try scratch.directory().appendingPathComponent("download.bin") }
    private func client(hosts: Set<String> = ["updates.example.org"], limits: NetworkLimits = NetworkLimits()) -> HTTPSClient {
        HTTPSClient(transport: net, allowedHosts: hosts, limits: limits)
    }
    private func failure(_ body: () async throws -> Void) async -> Error? {
        do {
            try await body()
            return nil
        } catch { return error }
    }

    @Test("a feed answered with any other status than 200 is an HTTP status error", arguments: [204, 301, 304, 404, 503])
    func feedStatusIsRefused(status: Int) async {
        let net = ScriptedHTTPTransport()
        net.on(feed, .response(status: status))
        let error = await failure { _ = try await HTTPSClient(transport: net, allowedHosts: [], limits: NetworkLimits()).fetchFeed(feed) }
        #expect(error as? UpdateError == .httpStatus(status), "status \(status)")
    }

    @Test("the feed body is returned on 200")
    func feedBodyIsReturnedOn200() async throws {
        net.on(feed, .response(status: 200, body: Data("feed".utf8)))
        let data = try await client().fetchFeed(feed)
        #expect(data == Data("feed".utf8))
    }

    @Test(
        "a transport failure maps onto an update error and cancellation stays distinct",
        arguments: [
            Failure(transport: .timedOut, matches: { ($0 as? UpdateError) == .network("the request timed out") }),
            Failure(transport: .tooManyRedirects, matches: { ($0 as? UpdateError) == .network("too many redirects") }),
            Failure(transport: .transport("connection reset"), matches: { ($0 as? UpdateError) == .network("connection reset") }),
            Failure(transport: .cancelled, matches: { $0 is CancellationError })
        ])
    func transportFailureMapsOntoUpdateErrors(row: Failure) async {
        let net = ScriptedHTTPTransport()
        net.on(feed, .failure(row.transport))
        let error = await failure { _ = try await HTTPSClient(transport: net, allowedHosts: [], limits: NetworkLimits()).fetchFeed(feed) }
        #expect(row.matches(error), "\(row.transport) became \(String(describing: error))")
    }

    @Test("a refused first URL is rejected before any request")
    func refusedFirstURLIsRejectedBeforeAnyRequest() async {
        let plain = URL(string: "http://updates.example.org/appcast.json")!
        let other = URL(string: "https://cdn.evil.example/appcast.json")!
        let insecure = await failure { _ = try await client().fetchFeed(plain) }
        let foreign = await failure { _ = try await client().fetchFeed(other) }
        #expect(insecure as? UpdateError == .insecureURL(plain.absoluteString))
        #expect(foreign as? UpdateError == .disallowedHost("cdn.evil.example"))
        #expect(net.requests.isEmpty)
    }

    @Test("a redirect inside the allowed hosts is followed")
    func redirectInsideTheAllowedHostsIsFollowed() async throws {
        let mirror = URL(string: "https://updates.example.org/v2/appcast.json")!
        net.on(feed, .redirect(to: mirror))
        net.on(mirror, .response(status: 200, body: Data("moved".utf8)))
        let data = try await client().fetchFeed(feed)
        #expect(data == Data("moved".utf8))
    }

    @Test("a redirect loop is a network error")
    func redirectLoopIsANetworkError() async {
        net.on(feed, .redirect(to: feed))
        let error = await failure { _ = try await client().fetchFeed(feed) }
        #expect(error as? UpdateError == .network("too many redirects"))
    }

    @Test("a download is checked for size and then hash")
    func downloadChecksSizeThenHash() async throws {
        let payload = Data("payload".utf8)
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let destination = try destination()
        net.on(archive, .response(status: 200, body: payload))
        try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: hash.uppercased())
        #expect(try Data(contentsOf: destination) == payload)
        let short = await failure { try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: "00") }
        #expect(short as? UpdateError == .hashMismatch)
        let tooSmall = await failure { try await client().download(archive, to: destination, expectedSize: 9, expectedSHA256: hash) }
        #expect(tooSmall as? UpdateError == .sizeMismatch(expected: 9, actual: 7))
    }

    @Test("the download limit is the smaller of the signed size and the global cap")
    func downloadLimitIsTheSmallerOfTheSignedSizeAndTheGlobalCap() async throws {
        let destination = try destination()
        net.on(archive, .response(status: 200, body: Data(count: 50)))
        var limits = NetworkLimits()
        limits.maxDownloadBytes = 20
        let capped = await failure { try await client(limits: limits).download(archive, to: destination, expectedSize: 40, expectedSHA256: "00") }
        #expect(capped as? UpdateError == .oversize(limit: 20))
        let signed = await failure { try await client().download(archive, to: destination, expectedSize: 10, expectedSHA256: "00") }
        #expect(signed as? UpdateError == .oversize(limit: 10))
    }

    @Test("the download status is checked before size and hash")
    func downloadStatusIsCheckedBeforeSizeAndHash() async throws {
        let destination = try destination()
        net.on(archive, .response(status: 404, body: Data("missing".utf8)))
        let error = await failure { try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: "00") }
        #expect(error as? UpdateError == .httpStatus(404))
    }
}
