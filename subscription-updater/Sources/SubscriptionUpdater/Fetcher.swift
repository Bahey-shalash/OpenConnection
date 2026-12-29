import Foundation
import HTTPTransport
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
    /// The largest list the parsers read. The download stops there too, so a larger list fails at once and not after 64 MiB.
    public static let maximumListBytes = 16 * 1024 * 1024
    public var maximumBodyBytes: Int
    public var maximumRedirects: Int
    public var requestTimeout: TimeInterval
    public var totalTimeout: TimeInterval
    public init(
        maximumBodyBytes: Int = FetchLimits.maximumListBytes, maximumRedirects: Int = 5, requestTimeout: TimeInterval = 30, totalTimeout: TimeInterval = 120
    ) {
        self.maximumBodyBytes = maximumBodyBytes
        self.maximumRedirects = maximumRedirects
        self.requestTimeout = requestTimeout
        self.totalTimeout = totalTimeout
    }
}

/// HTTPS-only fetcher over an injected `HTTPTransport`, which keeps cookies, caches and credentials out, follows only redirects
/// that pass `validateSubscriptionURL`, and caps the body. This type adds the list rules: validators out, 304 and 200 in,
/// and the transport's failures as `FetchError`.
public struct HTTPSFetcher: SubscriptionFetching {
    public var limits: FetchLimits
    private let transport: any HTTPTransport

    /// The default `transport` is the live adapter; the daemon's composition root is the one caller that relies on it.
    public init(limits: FetchLimits = FetchLimits(), transport: any HTTPTransport = URLSessionTransport(userAgent: "OpenConnection-SubscriptionUpdater/1")) {
        self.limits = limits
        self.transport = transport
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        let transportLimits = TransportLimits(maximumRedirects: limits.maximumRedirects, maximumBodyBytes: Int64(limits.maximumBodyBytes)) { url in
            (try? BlocklistParser.validateSubscriptionURL(url.absoluteString)) != nil
        }
        var headers: [String: String] = [:]
        if let etag = request.etag { headers["If-None-Match"] = etag }
        if let lastModified = request.lastModified { headers["If-Modified-Since"] = lastModified }
        let outgoing = HTTPRequest(url: request.url, headers: headers, timeout: limits.requestTimeout, totalTimeout: limits.totalTimeout)
        let response: HTTPResponse
        do { response = try await transport.get(outgoing, limits: transportLimits) } catch { throw Self.mapped(error) }
        let verdict: ResponsePolicy.Verdict
        do { verdict = try ResponsePolicy().evaluate(response, conditional: !headers.isEmpty) } catch {
            switch error {
            case .status(let code): throw FetchError.httpStatus(code)
            case .unexpectedNotModified: throw FetchError.unexpectedNotModified
            case .contentType: throw FetchError.unexpectedContent("content type")
            }
        }
        guard verdict == .content else { return .notModified }
        try Self.checkComplete(response)
        return .content(
            response.body, etag: response.headers["etag"], lastModified: response.headers["last-modified"],
            contentType: response.headers["content-type"])
    }

    /// Half a list parses well, so a body shorter than announced is refused. A compressed answer announces the compressed length, which says
    /// nothing about the body here. A server that announces no length cannot be checked; the size rule in the updater is what is left then.
    private static func checkComplete(_ response: HTTPResponse) throws(FetchError) {
        let encoding = response.headers["content-encoding"]?.lowercased() ?? "identity"
        guard encoding == "identity", let announced = response.headers["content-length"].flatMap({ Int($0) }), response.body.count < announced
        else { return }
        throw .incompleteBody(received: response.body.count, announced: announced)
    }

    private static func mapped(_ error: HTTPTransportError) -> FetchError {
        switch error {
        case .refusedURL(let url): return .insecureURL(url)
        case .refusedRedirect(let url): return .redirectDowngrade(url)
        case .tooManyRedirects: return .tooManyRedirects
        case .bodyTooLarge(let limit): return .bodyTooLarge(limit: Int(limit))
        case .timedOut: return .timeout
        case .cancelled: return .cancelled
        case .transport(let message): return .transport(message)
        }
    }
}
