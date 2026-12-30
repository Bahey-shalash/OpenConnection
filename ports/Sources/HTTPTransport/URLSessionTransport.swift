import CryptoKit
import Darwin
import Foundation

/// The HTTP adapter. Each request gets a fresh ephemeral session: no cookies, caches or stored credentials, TLS 1.2 at
/// least, and every redirect checked against the limits before it is followed.
public struct URLSessionTransport: HTTPTransport {
    private let userAgent: String
    private let configure: @Sendable (URLSessionConfiguration) -> Void

    public init(userAgent: String) {
        self.init(userAgent: userAgent, configure: { _ in })
    }

    /// For the contract tests (`@testable import`), which install a `URLProtocol` stub. Not part of the public API.
    init(userAgent: String, configure: @escaping @Sendable (URLSessionConfiguration) -> Void) {
        self.userAgent = userAgent
        self.configure = configure
    }

    public func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse {
        let outcome = try await run(request, limits: limits, sink: MemorySink())
        return HTTPResponse(status: outcome.status, headers: outcome.headers, finalURL: outcome.finalURL, body: outcome.body)
    }

    public func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload {
        let sink: FileSink
        do { sink = try FileSink(destination) } catch { throw .transport("cannot create \(destination.path): \(error)") }
        let outcome = try await run(request, limits: limits, sink: sink)
        return HTTPDownload(
            status: outcome.status, headers: outcome.headers, finalURL: outcome.finalURL, byteCount: outcome.byteCount, sha256: outcome.sha256)
    }

    private func run(_ request: HTTPRequest, limits: TransportLimits, sink: some BodySink) async throws(HTTPTransportError) -> Outcome {
        guard limits.permits(request.url) else { throw .refusedURL(request.url.absoluteString) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = request.timeout
        configuration.timeoutIntervalForResource = request.totalTimeout
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configure(configuration)
        var urlRequest = URLRequest(url: request.url)
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let collector = Collector(limits: limits, sink: sink)
        let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: urlRequest)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<Outcome, HTTPTransportError>, Never>) in
                collector.start(task, continuation)
            }
        } onCancel: {
            collector.cancel(task)
        }
        return try result.get()
    }
}

struct Outcome: Sendable {
    var status: Int
    var headers: [String: String]
    var finalURL: URL
    var body: Data
    var byteCount: Int64
    var sha256: String
}

protocol BodySink: AnyObject, Sendable {
    func write(_ data: Data) throws
    /// The collected body (empty for a file) once everything was written.
    func finish() throws -> Data
}

final class MemorySink: BodySink, @unchecked Sendable {
    private var data = Data()
    func write(_ chunk: Data) { data.append(chunk) }
    func finish() -> Data { data }
}

final class FileSink: BodySink, @unchecked Sendable {
    private let handle: FileHandle

    init(_ url: URL) throws {
        unlink(url.path)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    func write(_ chunk: Data) throws { try handle.write(contentsOf: chunk) }
    func finish() throws -> Data {
        try handle.synchronize()
        try handle.close()
        return Data()
    }
}

/// Receives one task's callbacks. Every callback arrives on the session's serial delegate queue; `lock` covers `cancel`,
/// which comes from the caller's task.
/// Internal and not private, so a test can play a completion that comes first.
final class Collector<Sink: BodySink>: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limits: TransportLimits
    private let sink: Sink
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result<Outcome, HTTPTransportError>, Never>?
    /// The result of a task that ended before `start` stored its continuation, which a cancellation can bring about.
    private var early: Result<Outcome, HTTPTransportError>?
    private var response: HTTPURLResponse?
    private var failure: HTTPTransportError?
    private var redirects = 0
    private var byteCount: Int64 = 0
    private var hasher = SHA256()

    init(limits: TransportLimits, sink: Sink) {
        self.limits = limits
        self.sink = sink
    }

    func start(_ task: URLSessionTask, _ continuation: CheckedContinuation<Result<Outcome, HTTPTransportError>, Never>) {
        let ended = lock.withLock {
            if early == nil { self.continuation = continuation }
            return early
        }
        if let ended { return continuation.resume(returning: ended) }
        task.resume()
    }

    func cancel(_ task: URLSessionTask) {
        lock.withLock { if failure == nil { failure = .cancelled } }
        task.cancel()
    }

    private func fail(_ error: HTTPTransportError, _ task: URLSessionTask) {
        lock.withLock { if failure == nil { failure = error } }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        redirects += 1
        guard redirects <= limits.maximumRedirects else {
            fail(.tooManyRedirects, task)
            return completionHandler(nil)
        }
        guard let url = request.url, limits.permits(url) else {
            fail(.refusedRedirect(request.url?.absoluteString ?? ""), task)
            return completionHandler(nil)
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            fail(.transport("not an HTTP response"), dataTask)
            return completionHandler(.cancel)
        }
        if http.expectedContentLength > limits.maximumBodyBytes {
            fail(.bodyTooLarge(limit: limits.maximumBodyBytes), dataTask)
            return completionHandler(.cancel)
        }
        self.response = http
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        byteCount += Int64(data.count)
        guard byteCount <= limits.maximumBodyBytes else { return fail(.bodyTooLarge(limit: limits.maximumBodyBytes), dataTask) }
        hasher.update(data: data)
        do { try sink.write(data) } catch { fail(.transport("cannot write the body: \(error)"), dataTask) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<Outcome, HTTPTransportError>
        let recorded = lock.withLock { failure }
        if let recorded {
            result = .failure(recorded)
        } else if let error {
            result = .failure(Self.map(error))
        } else if let response, let url = response.url {
            do {
                let body = try sink.finish()
                let headers = Dictionary(
                    response.allHeaderFields.compactMap { key, value in (key as? String).map { ($0.lowercased(), "\(value)") } },
                    uniquingKeysWith: { _, last in last })
                let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                result = .success(Outcome(status: response.statusCode, headers: headers, finalURL: url, body: body, byteCount: byteCount, sha256: digest))
            } catch {
                result = .failure(.transport("cannot finish the body: \(error)"))
            }
        } else {
            result = .failure(.transport("no HTTP response"))
        }
        let next = lock.withLock {
            defer { continuation = nil }
            if continuation == nil { early = result }
            return continuation
        }
        next?.resume(returning: result)
    }

    private static func map(_ error: Error) -> HTTPTransportError {
        guard let error = error as? URLError else { return .transport("\(error)") }
        switch error.code {
        case .timedOut: return .timedOut
        case .cancelled: return .cancelled
        default: return .transport("URLError \(error.code.rawValue)")
        }
    }
}
