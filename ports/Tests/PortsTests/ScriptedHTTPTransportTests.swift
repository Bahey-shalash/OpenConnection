import Foundation
import HTTPTransport
import PortsTestSupport
import SharedTestSupport
import Testing

struct ScriptedHTTPTransportTests {
    private let base = URL(string: "https://lists.example.test/files")!
    private let outside = URL(string: "https://elsewhere.example.test/x")!
    private let scratch = ScratchFolder("ports-http")

    @Test("set replaces what was queued")
    func setReplacesWhatWasQueued() async throws {
        let transport = ScriptedHTTPTransport()
        let url = URL(string: "https://lists.example.test/feed")!
        let limits = TransportLimits(maximumBodyBytes: 100)
        transport.on(url, .response(status: 200, body: Data("one".utf8)))
        transport.on(url, .response(status: 200, body: Data("two".utf8)))
        transport.set(url, .response(status: 200, body: Data("three".utf8)))
        for _ in 0..<2 {
            let response = try await transport.get(HTTPRequest(url: url), limits: limits)
            #expect(response.body == Data("three".utf8))
        }
    }

    @Test("a responder sees every hop with the original headers, and the limits still apply to it")
    func responderSeesEveryHopAndStillMeetsTheLimits() async throws {
        let transport = ScriptedHTTPTransport()
        let seen = Recorder()
        transport.respond { request in
            seen.add("\(request.url.path) \(request.headers["If-None-Match"] ?? "-")")
            return request.url.path == "/hop"
                ? .redirect(to: URL(string: "https://lists.example.test/ok")!) : .response(status: 200, body: Data("hi".utf8))
        }
        let limits = TransportLimits.hosts(["lists.example.test"], maximumBodyBytes: 100)
        let request = HTTPRequest(url: URL(string: "https://lists.example.test/hop")!, headers: ["If-None-Match": "v1"])
        let response = try await transport.get(request, limits: limits)
        #expect(response.body == Data("hi".utf8))
        #expect(seen.items == ["/hop v1", "/ok v1"])
        transport.respond { _ in .redirect(to: URL(string: "https://other.example.test/")!) }
        do {
            _ = try await transport.get(request, limits: limits)
            Issue.record("the host limit applies to a responder's redirects too")
        } catch { #expect(error == .refusedRedirect("https://other.example.test/")) }
    }

    @Test("it meets the HTTP transport contract")
    func meetsTheHTTPTransportContract() async throws {
        let transport = ScriptedHTTPTransport()
        transport.on(base.appendingPathComponent("ok"), .response(status: 200, headers: ["X-Test": "1"], body: Data("hello".utf8)))
        transport.on(base.appendingPathComponent("big"), .response(status: 200, body: Data(repeating: 7, count: 1_000)))
        transport.on(base.appendingPathComponent("hop"), .redirect(to: base.appendingPathComponent("ok")))
        transport.on(base.appendingPathComponent("away"), .redirect(to: outside))
        transport.on(base.appendingPathComponent("notfound"), .response(status: 404))
        try await HTTPTransportContract.verify(transport, base: base, outside: outside, scratch: try scratch.directory())
    }
}
