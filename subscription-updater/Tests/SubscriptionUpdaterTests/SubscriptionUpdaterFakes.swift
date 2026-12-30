import Foundation
import HTTPTransport
import PolicyCore
import PortsTestSupport
import SharedTestSupport

@testable import SubscriptionUpdater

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
/// It waits by yielding until the task is cancelled, not by sleeping.
final class HangingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var began = false
    var started: Bool { lock.withLock { began } }

    func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        lock.withLock { began = true }
        while !Task.isCancelled { await Task.yield() }
        throw .cancelled
    }

    func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        throw .transport("not used")
    }
}

/// Does something else while a request is under way, such as the person changing the list, and then answers as `base` does.
final class InterruptedTransport: HTTPTransport {
    let base: any HTTPTransport
    let meanwhile = LockedBox<(@Sendable () async throws -> Void)?>(nil)
    init(_ base: any HTTPTransport) { self.base = base }

    func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        do { try await meanwhile.value?() } catch { throw .transport("the change during the download failed: \(error)") }
        return try await base.get(request, limits: limits)
    }

    func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        throw .transport("not used")
    }
}

extension SubscriptionUpdater {
    /// The old one-call form of an update: prepares it and commits it at once, as a caller that stores nothing separately would. The
    /// tests that look at what an update records read the same either way; the ones that need an apply between the two use
    /// `prepare` and `commit`.
    func update(id: String, policy: Policy, force: Bool = false) async throws -> UpdateResult {
        let result = try await prepare(id: id, policy: policy, force: force)
        if let pending = result.pending { try commit(pending) }
        return result
    }
}

extension UpdateOutcome {
    /// The message of a failed update, nil for any other outcome.
    var failureMessage: String? { if case .failed(let message) = self { message } else { nil } }
}
