import Foundation
import CryptoKit
@testable import OpenConnectionUpdater

/// URLProtocol stub: responses are registered per URL, nothing touches the network.
final class StubURLProtocol: URLProtocol {
    struct Stub {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
        var redirectTo: URL?
    }
    nonisolated(unsafe) static var stubs: [String: Stub] = [:]
    nonisolated(unsafe) static var requested: [String] = []
    static let lock = NSLock()

    static func register(_ url: String, _ stub: Stub) {
        lock.lock()
        stubs[url] = stub
        lock.unlock()
    }
    static func reset() {
        lock.lock()
        stubs = [:]
        requested = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        Self.requested.append(url.absoluteString)
        let stub = Self.stubs[url.absoluteString]
        Self.lock.unlock()
        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if let to = stub.redirectTo {
            let resp = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": to.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: resp)
            // If the delegate refuses the redirect, the 302 itself becomes the final response.
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers = stub.headers
        headers["Content-Length"] = String(stub.body.count)
        let resp = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: c)
    }
}

struct FakeVerifier: BundleVerifier {
    var error: UpdateError?
    func verify(candidate: URL, runningApp: URL) throws { if let error { throw error } }
}

/// "Unpacks" by copying a prepared app into the destination, so no archive tool is needed.
struct FakeUnarchiver: Unarchiver {
    var source: URL?
    func unpack(archive: URL, into destination: URL) throws {
        if let source { try FileManager.default.copyItem(at: source, to: destination.appendingPathComponent(source.lastPathComponent)) }
    }
}

struct FailingOps: InstallFileOps {
    enum Step { case swap, move, copy }
    var failOn: Set<Step>
    var base = DefaultInstallFileOps()
    func copy(_ f: URL, to: URL) throws {
        if failOn.contains(.copy) { throw CocoaError(.fileWriteUnknown) }
        try base.copy(f, to: to)
    }
    func swap(_ a: URL, _ b: URL) throws {
        if failOn.contains(.swap) { throw CocoaError(.fileWriteUnknown) }
        try base.swap(a, b)
    }
    func move(_ f: URL, to: URL) throws {
        if failOn.contains(.move) { throw CocoaError(.fileWriteUnknown) }
        try base.move(f, to: to)
    }
    func remove(_ u: URL) throws { try base.remove(u) }
}

enum Fixture {
    static func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("oc-updater-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    @discardableResult
    static func makeApp(
        in dir: URL, name: String = "OpenConnection", id: String = "org.example.openconnection",
        version: String, build: Int, marker: String = ""
    ) -> URL {
        let app = dir.appendingPathComponent("\(name).app")
        let contents = app.appendingPathComponent("Contents")
        try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": String(build)]
        try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        try! Data((marker.isEmpty ? version : marker).utf8).write(to: contents.appendingPathComponent("marker.txt"))
        return app
    }
    static func marker(_ app: URL) -> String { String(data: try! Data(contentsOf: app.appendingPathComponent("Contents/marker.txt")), encoding: .utf8)! }

    static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func item(
        version: String = "2.0", build: Int = 20, channel: Channel = .stable, minOS: String = "15.0",
        payload: Data = Data("payload".utf8), host: String = "updates.example.org"
    ) -> AppcastItem {
        AppcastItem(
            version: Version(version)!, build: build, channel: channel, minimumOS: Version(minOS)!,
            releaseNotesURL: URL(string: "https://\(host)/notes/\(version).html")!,
            downloadURL: URL(string: "https://\(host)/OpenConnection-\(version).zip")!,
            sha256: sha(payload), size: Int64(payload.count))
    }
    static func feedData(_ items: [AppcastItem], key: Curve25519.Signing.PrivateKey, date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Data {
        try! AppcastSigner.encode(try! AppcastSigner.sign(Appcast(generatedAt: date, items: items), with: key))
    }
}

/// Fails the n-th call (0-based) to `move`, and optionally every swap.
final class FlakyOps: InstallFileOps {
    var failMoves: Set<Int>
    var failSwap: Bool
    private var moves = 0
    let base = DefaultInstallFileOps()
    init(failMoves: Set<Int> = [], failSwap: Bool = false) {
        self.failMoves = failMoves
        self.failSwap = failSwap
    }
    func copy(_ f: URL, to: URL) throws { try base.copy(f, to: to) }
    func swap(_ a: URL, _ b: URL) throws {
        if failSwap { throw CocoaError(.fileWriteUnknown) }
        try base.swap(a, b)
    }
    func move(_ f: URL, to: URL) throws {
        defer { moves += 1 }
        if failMoves.contains(moves) { throw CocoaError(.fileWriteUnknown) }
        try base.move(f, to: to)
    }
    func remove(_ u: URL) throws { try base.remove(u) }
}

/// Passes the first `passes` calls, then throws.
final class CountingVerifier: BundleVerifier {
    var passes: Int
    let error: UpdateError
    var calls = 0
    init(passes: Int, error: UpdateError = .codeSignatureInvalid("installed copy")) {
        self.passes = passes
        self.error = error
    }
    func verify(candidate: URL, runningApp: URL) throws {
        calls += 1
        if calls > passes { throw error }
    }
}
