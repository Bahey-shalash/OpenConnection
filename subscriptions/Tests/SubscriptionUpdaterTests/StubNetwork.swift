import Foundation
import HTTPTransport
import PortsTestSupport

/// A scripted network for the updater tests: one handler answers every request, as the old URLProtocol stub did, but through the
/// HTTP port, so the transport's own limits (HTTPS only, redirect hops, body cap) apply exactly as in production. Each test owns one.
final class StubNetwork: @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    let transport = ScriptedHTTPTransport()
    private let lock = NSLock()
    private var handler: ((HTTPRequest) -> Reply)?
    private var log: [HTTPRequest] = []

    init() {
        transport.respond { [unowned self] request in
            let handler = lock.withLock {
                log.append(request)
                return self.handler
            }
            guard let reply = handler?(request) else { return .failure(.transport("cannot connect")) }
            if (300..<400).contains(reply.status), let location = reply.headers["Location"], let target = URL(string: location, relativeTo: request.url) {
                return .redirect(to: target.absoluteURL)
            }
            return .response(status: reply.status, headers: reply.headers, body: reply.body)
        }
    }

    /// Replaces the handler and forgets the requests seen so far.
    func reset(_ handler: @escaping (HTTPRequest) -> Reply) {
        lock.withLock {
            self.handler = handler
            log = []
        }
    }

    /// Every hop that reached the handler, redirect targets included.
    var seen: [HTTPRequest] { lock.withLock { log } }
}

/// A transport that never answers, so a cancel is the only way the call ends (and then it says `cancelled`, as the live adapter does).
final class HangingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var began = false
    var started: Bool { lock.withLock { began } }

    func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        lock.withLock { began = true }
        do { try await Task.sleep(nanoseconds: 3_600_000_000_000) } catch { throw .cancelled }
        throw .timedOut
    }

    func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        throw .transport("not used")
    }
}
