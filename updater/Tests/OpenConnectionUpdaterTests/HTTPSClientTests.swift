import CryptoKit
import HTTPTransport
import PortsTestSupport
import XCTest

@testable import OpenConnectionUpdater

/// DIP-UPD-02: what an answer means is decided by `HTTPSClient` and `ResponsePolicy`; the transport is a script.
final class HTTPSClientTests: XCTestCase {
    let feed = URL(string: "https://updates.example.org/appcast.json")!
    let archive = URL(string: "https://updates.example.org/OpenConnection-2.0.zip")!
    let net = ScriptedHTTPTransport()
    var destination: URL!

    override func setUp() { destination = Fixture.tempDir().appendingPathComponent("download.bin") }
    override func tearDown() { try? FileManager.default.removeItem(at: destination.deletingLastPathComponent()) }

    private func client(hosts: Set<String> = ["updates.example.org"], limits: NetworkLimits = NetworkLimits()) -> HTTPSClient {
        HTTPSClient(transport: net, allowedHosts: hosts, limits: limits)
    }
    private func failure(_ body: () async throws -> Void) async -> Error? {
        do {
            try await body()
            return nil
        } catch { return error }
    }

    func testFeedStatusTable() async {
        for status in [204, 301, 304, 404, 503] {
            let net = ScriptedHTTPTransport()
            net.on(feed, .response(status: status))
            let error = await failure { _ = try await HTTPSClient(transport: net, allowedHosts: [], limits: NetworkLimits()).fetchFeed(feed) }
            XCTAssertEqual(error as? UpdateError, .httpStatus(status), "status \(status)")
        }
    }

    func testFeedBodyIsReturnedOn200() async throws {
        net.on(feed, .response(status: 200, body: Data("feed".utf8)))
        let data = try await client().fetchFeed(feed)
        XCTAssertEqual(data, Data("feed".utf8))
    }

    func testTransportFailuresMapOntoUpdateErrorsAndCancellationStaysDistinct() async {
        let rows: [(HTTPTransportError, (Error?) -> Bool)] = [
            (.timedOut, { ($0 as? UpdateError) == .network("the request timed out") }),
            (.tooManyRedirects, { ($0 as? UpdateError) == .network("too many redirects") }),
            (.transport("connection reset"), { ($0 as? UpdateError) == .network("connection reset") }),
            (.cancelled, { $0 is CancellationError })
        ]
        for (transportError, matches) in rows {
            let net = ScriptedHTTPTransport()
            net.on(feed, .failure(transportError))
            let error = await failure { _ = try await HTTPSClient(transport: net, allowedHosts: [], limits: NetworkLimits()).fetchFeed(feed) }
            XCTAssertTrue(matches(error), "\(transportError) became \(String(describing: error))")
        }
    }

    func testRefusedFirstURLIsRejectedBeforeAnyRequest() async {
        let plain = URL(string: "http://updates.example.org/appcast.json")!
        let other = URL(string: "https://cdn.evil.example/appcast.json")!
        let insecure = await failure { _ = try await client().fetchFeed(plain) }
        let foreign = await failure { _ = try await client().fetchFeed(other) }
        XCTAssertEqual(insecure as? UpdateError, .insecureURL(plain.absoluteString))
        XCTAssertEqual(foreign as? UpdateError, .disallowedHost("cdn.evil.example"))
        XCTAssertTrue(net.requests.isEmpty)
    }

    func testRedirectInsideTheAllowedHostsIsFollowed() async throws {
        let mirror = URL(string: "https://updates.example.org/v2/appcast.json")!
        net.on(feed, .redirect(to: mirror))
        net.on(mirror, .response(status: 200, body: Data("moved".utf8)))
        let data = try await client().fetchFeed(feed)
        XCTAssertEqual(data, Data("moved".utf8))
    }

    func testRedirectLoopIsANetworkError() async {
        net.on(feed, .redirect(to: feed))
        let error = await failure { _ = try await client().fetchFeed(feed) }
        XCTAssertEqual(error as? UpdateError, .network("too many redirects"))
    }

    func testDownloadChecksSizeThenHash() async throws {
        let payload = Data("payload".utf8)
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        net.on(archive, .response(status: 200, body: payload))
        try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: hash.uppercased())
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        let short = await failure { try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: "00") }
        XCTAssertEqual(short as? UpdateError, .hashMismatch)
        let tooSmall = await failure { try await client().download(archive, to: destination, expectedSize: 9, expectedSHA256: hash) }
        XCTAssertEqual(tooSmall as? UpdateError, .sizeMismatch(expected: 9, actual: 7))
    }

    func testDownloadLimitIsTheSmallerOfTheSignedSizeAndTheGlobalCap() async {
        net.on(archive, .response(status: 200, body: Data(count: 50)))
        var limits = NetworkLimits()
        limits.maxDownloadBytes = 20
        let capped = await failure { try await client(limits: limits).download(archive, to: destination, expectedSize: 40, expectedSHA256: "00") }
        XCTAssertEqual(capped as? UpdateError, .oversize(limit: 20))
        let signed = await failure { try await client().download(archive, to: destination, expectedSize: 10, expectedSHA256: "00") }
        XCTAssertEqual(signed as? UpdateError, .oversize(limit: 10))
    }

    func testDownloadStatusIsCheckedBeforeSizeAndHash() async {
        net.on(archive, .response(status: 404, body: Data("missing".utf8)))
        let error = await failure { try await client().download(archive, to: destination, expectedSize: 7, expectedSHA256: "00") }
        XCTAssertEqual(error as? UpdateError, .httpStatus(404))
    }
}
