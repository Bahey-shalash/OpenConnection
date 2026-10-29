import Clocks
import FileSystemPort
import Foundation
import GroupMembershipPort
@testable import HTTPTransport
import PortsTestSupport
import XCTest

/// Each port's contract, run once against the live adapter and once against the fake.
final class FileSystemContractTests: XCTestCase {
    func testTheLiveFileSystemMeetsTheContract() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ports-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNoThrow(try FileSystemContract.verify(LiveFileSystem(), root: root.resolvingSymlinksInPath()))
    }

    func testTheInMemoryFileSystemMeetsTheContract() throws {
        let fs = InMemoryFileSystem()
        let root = URL(fileURLWithPath: "/store")
        try fs.createDirectory(root, mode: 0o700)
        XCTAssertNoThrow(try FileSystemContract.verify(fs, root: root))
    }

    func testTheInMemoryFileSystemWithoutSwapStillMeetsTheContract() throws {
        let fs = InMemoryFileSystem()
        fs.swapSupported = false
        try fs.createDirectory(URL(fileURLWithPath: "/store"), mode: 0o700)
        XCTAssertNoThrow(try FileSystemContract.verify(fs, root: URL(fileURLWithPath: "/store")))
    }
}

final class ClockContractTests: XCTestCase {
    func testTheSystemClockMeetsTheContract() async throws {
        let clock = SystemClock(chunk: 0.01)
        // The live clock moves by itself; the contract's sleep of 0.05 s ends on its own.
        try await ClockContract.verify(clock) { _ in }
    }

    func testTheManualClockMeetsTheContract() async throws {
        let clock = ManualClock()
        try await ClockContract.verify(clock) { seconds in
            await clock.waitForSleepers()
            clock.advance(by: seconds)
        }
    }
}

final class GroupMembershipContractTests: XCTestCase {
    func testTheDirectoryGroupMembershipMeetsTheContract() throws { XCTAssertNoThrow(try GroupMembershipContract.verify(DirectoryGroupMembership())) }

    func testTheFixedGroupMembershipMeetsTheContract() throws { XCTAssertNoThrow(try GroupMembershipContract.verify(FixedGroupMembership.admins([0]))) }
}

final class HTTPTransportContractTests: XCTestCase {
    private let base = URL(string: "https://lists.example.test/files")!
    private let outside = URL(string: "https://elsewhere.example.test/x")!

    func testTheURLSessionTransportMeetsTheContract() async throws {
        StubProtocol.routes = [
            "/files/ok": .init(status: 200, headers: ["X-Test": "1"], body: Data("hello".utf8)),
            "/files/big": .init(status: 200, body: Data(repeating: 7, count: 1_000)),
            "/files/hop": .init(status: 302, headers: ["Location": base.appendingPathComponent("ok").absoluteString]),
            "/files/away": .init(status: 302, headers: ["Location": outside.absoluteString]),
            "/files/notfound": .init(status: 404)
        ]
        let transport = URLSessionTransport(userAgent: "PortsTests/1") { $0.protocolClasses = [StubProtocol.self] }
        let scratch = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await HTTPTransportContract.verify(transport, base: base, outside: outside, scratch: scratch)
    }

    func testTheScriptedTransportMeetsTheContract() async throws {
        let transport = ScriptedHTTPTransport()
        transport.on(base.appendingPathComponent("ok"), .response(status: 200, headers: ["X-Test": "1"], body: Data("hello".utf8)))
        transport.on(base.appendingPathComponent("big"), .response(status: 200, body: Data(repeating: 7, count: 1_000)))
        transport.on(base.appendingPathComponent("hop"), .redirect(to: base.appendingPathComponent("ok")))
        transport.on(base.appendingPathComponent("away"), .redirect(to: outside))
        transport.on(base.appendingPathComponent("notfound"), .response(status: 404))
        let scratch = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await HTTPTransportContract.verify(transport, base: base, outside: outside, scratch: scratch)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ports-http-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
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
