import CryptoKit
import Foundation
import HTTPTransport

/// An HTTP transport that answers from a script. It applies the same limits the live adapter does (HTTPS, the URL check on
/// every hop, the redirect count and the body cap), so a store tested against it meets the same refusals.
public final class ScriptedHTTPTransport: HTTPTransport, @unchecked Sendable {
    public enum Reply: Sendable {
        case response(status: Int, headers: [String: String] = [:], body: Data = Data())
        /// A redirect to another URL, followed (or refused) like the live adapter would.
        case redirect(to: URL)
        case failure(HTTPTransportError)
    }

    private let lock = NSLock()
    private var replies: [String: [Reply]] = [:]
    private var log: [HTTPRequest] = []
    private var responder: (@Sendable (HTTPRequest) -> Reply?)?

    public init() {}

    /// Queues `reply` for the next request to `url`. When a URL's queue holds one reply, it answers every request.
    public func on(_ url: URL, _ reply: Reply) {
        lock.withLock { replies[url.absoluteString, default: []].append(reply) }
    }

    /// Makes `reply` the only answer for `url` from now on, replacing anything queued: a feed that changes between two checks.
    public func set(_ url: URL, _ reply: Reply) {
        lock.withLock { replies[url.absoluteString] = [reply] }
    }

    /// Answers every URL from `handler`, for scripts that depend on the request (its headers, or what an earlier test step changed).
    /// It sees each hop, redirect targets included, with the original headers. A nil answer is "no scripted reply". The queues
    /// from `on` are not used while a handler is set.
    public func respond(_ handler: @escaping @Sendable (HTTPRequest) -> Reply?) {
        lock.withLock { responder = handler }
    }

    /// Every request made so far, oldest first (redirect hops are not listed).
    public var requests: [HTTPRequest] { lock.withLock { log } }

    public func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        let (status, headers, url, body) = try resolve(request, limits: limits)
        return HTTPResponse(status: status, headers: headers, finalURL: url, body: body)
    }

    public func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        let (status, headers, url, body) = try resolve(request, limits: limits)
        do { try body.write(to: destination, options: .atomic) } catch { throw .transport("cannot write \(destination.path): \(error)") }
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return HTTPDownload(status: status, headers: headers, finalURL: url, byteCount: Int64(body.count), sha256: digest)
    }

    private func resolve(_ request: HTTPRequest, limits: TransportLimits) throws(HTTPTransportError) -> (Int, [String: String], URL, Data) {
        lock.withLock { log.append(request) }
        guard limits.permits(request.url) else { throw .refusedURL(request.url.absoluteString) }
        var url = request.url
        var redirects = 0
        while true {
            switch next(for: url, request: request) {
            case .response(let status, let headers, let body):
                guard Int64(body.count) <= limits.maximumBodyBytes else { throw .bodyTooLarge(limit: limits.maximumBodyBytes) }
                return (status, headers, url, body)
            case .redirect(let target):
                redirects += 1
                guard redirects <= limits.maximumRedirects else { throw .tooManyRedirects }
                guard limits.permits(target) else { throw .refusedRedirect(target.absoluteString) }
                url = target
            case .failure(let error):
                throw error
            case nil:
                throw .transport("no scripted reply for \(url.absoluteString)")
            }
        }
    }

    private func next(for url: URL, request: HTTPRequest) -> Reply? {
        if let responder = lock.withLock({ responder }) {
            var hop = request
            hop.url = url
            return responder(hop)
        }
        return lock.withLock {
            guard var queue = replies[url.absoluteString], let first = queue.first else { return nil }
            if queue.count > 1 {
                queue.removeFirst()
                replies[url.absoluteString] = queue
            }
            return first
        }
    }
}
