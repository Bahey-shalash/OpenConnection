import Foundation
import PolicyCore

public struct FetchRequest: Sendable {
    public var url: URL
    public var etag: String?
    public var lastModified: String?
    public init(url: URL, etag: String? = nil, lastModified: String? = nil) {
        self.url = url
        self.etag = etag
        self.lastModified = lastModified
    }
}

public enum FetchResponse: Sendable, Equatable {
    case notModified
    case content(Data, etag: String?, lastModified: String?, contentType: String?)
}

public protocol SubscriptionFetching: Sendable {
    func fetch(_ request: FetchRequest) async throws -> FetchResponse
}

public struct FetchLimits: Sendable {
    public var maximumBodyBytes: Int
    public var maximumRedirects: Int
    public var requestTimeout: TimeInterval
    public var totalTimeout: TimeInterval
    public init(maximumBodyBytes: Int = 64 * 1024 * 1024, maximumRedirects: Int = 5, requestTimeout: TimeInterval = 30, totalTimeout: TimeInterval = 120) {
        self.maximumBodyBytes = maximumBodyBytes
        self.maximumRedirects = maximumRedirects
        self.requestTimeout = requestTimeout
        self.totalTimeout = totalTimeout
    }
}

/// HTTPS-only URLSession fetcher. A fresh ephemeral session per request keeps cookies, caches and credentials out.
public struct HTTPSFetcher: SubscriptionFetching {
    public var limits: FetchLimits
    /// Tests inject URLProtocol stubs here. Production passes nil.
    public var protocolClasses: [AnyClass]?
    public init(limits: FetchLimits = FetchLimits(), protocolClasses: [AnyClass]? = nil) {
        self.limits = limits
        self.protocolClasses = protocolClasses
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        guard request.url.scheme?.lowercased() == "https", (try? BlocklistParser.validateSubscriptionURL(request.url.absoluteString)) != nil else {
            throw FetchError.insecureURL(request.url.absoluteString)
        }
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = limits.requestTimeout
        config.timeoutIntervalForResource = limits.totalTimeout
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        if let protocolClasses { config.protocolClasses = protocolClasses }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.setValue("OpenConnection-SubscriptionUpdater/1", forHTTPHeaderField: "User-Agent")
        if let etag = request.etag { urlRequest.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lm = request.lastModified { urlRequest.setValue(lm, forHTTPHeaderField: "If-Modified-Since") }
        let sentConditional = request.etag != nil || request.lastModified != nil
        let collector = Collector(limits: limits)
        let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: urlRequest)
        let outcome: Collector.Outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Collector.Outcome, Never>) in
                collector.start(task, continuation: cont)
            }
        } onCancel: {
            task.cancel()
        }
        if let error = outcome.error { throw error }
        guard let http = outcome.response else { throw FetchError.transport("No HTTP response") }
        if http.statusCode == 304 {
            guard sentConditional else { throw FetchError.unexpectedNotModified }
            return .notModified
        }
        guard http.statusCode == 200 else { throw FetchError.httpStatus(http.statusCode) }
        return .content(
            outcome.data, etag: http.value(forHTTPHeaderField: "ETag"), lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
            contentType: http.value(forHTTPHeaderField: "Content-Type"))
    }
}

private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Outcome {
        var data: Data
        var response: HTTPURLResponse?
        var error: FetchError?
    }
    private let limits: FetchLimits
    private let lock = NSLock()
    private var data = Data()
    private var response: HTTPURLResponse?
    private var failure: FetchError?
    private var redirects = 0
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var finished = false

    init(limits: FetchLimits) { self.limits = limits }

    func start(_ task: URLSessionTask, continuation: CheckedContinuation<Outcome, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }
    private func fail(_ error: FetchError) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirects += 1
        let count = redirects
        lock.unlock()
        guard count <= limits.maximumRedirects else {
            fail(.tooManyRedirects)
            task.cancel()
            completionHandler(nil)
            return
        }
        guard let target = request.url, target.scheme?.lowercased() == "https", (try? BlocklistParser.validateSubscriptionURL(target.absoluteString)) != nil
        else {
            fail(.redirectDowngrade(request.url?.absoluteString ?? "?"))
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            fail(.transport("Non-HTTP response"))
            completionHandler(.cancel)
            return
        }
        lock.lock()
        self.response = http
        lock.unlock()
        if http.expectedContentLength > Int64(limits.maximumBodyBytes) {
            fail(.bodyTooLarge(limit: limits.maximumBodyBytes))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        let tooBig = data.count + chunk.count > limits.maximumBodyBytes
        if !tooBig { data.append(chunk) }
        lock.unlock()
        if tooBig {
            fail(.bodyTooLarge(limit: limits.maximumBodyBytes))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        var result = Outcome(data: data, response: response, error: failure)
        if result.error == nil, let error {
            let ns = error as NSError
            switch ns.code {
            case NSURLErrorTimedOut: result.error = .timeout
            case NSURLErrorCancelled: result.error = .cancelled
            default: result.error = .transport(ns.localizedDescription)
            }
        }
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }
}
