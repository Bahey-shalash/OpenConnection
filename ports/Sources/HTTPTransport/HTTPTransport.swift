import Foundation

/// One GET request. The transport adds nothing beyond these headers: no cookies, caches or stored credentials.
public struct HTTPRequest: Sendable, Equatable {
    public var url: URL
    public var headers: [String: String]
    /// Longest wait for the next bytes.
    public var timeout: TimeInterval
    /// Longest time for the whole exchange, redirects and body included.
    public var totalTimeout: TimeInterval

    public init(url: URL, headers: [String: String] = [:], timeout: TimeInterval = 30, totalTimeout: TimeInterval = 120) {
        self.url = url
        self.headers = headers
        self.timeout = timeout
        self.totalTimeout = totalTimeout
    }
}

/// What a caller allows a request to do. Every URL the request reaches, the first and each redirect target, must pass
/// `allows`; HTTPS is required whatever `allows` says.
public struct TransportLimits: Sendable {
    public var maximumRedirects: Int
    public var maximumBodyBytes: Int64
    public var allows: @Sendable (URL) -> Bool

    public init(maximumRedirects: Int = 5, maximumBodyBytes: Int64, allows: @escaping @Sendable (URL) -> Bool = { _ in true }) {
        self.maximumRedirects = maximumRedirects
        self.maximumBodyBytes = maximumBodyBytes
        self.allows = allows
    }

    /// Only these hosts (compared in lower case). An empty set allows any host.
    public static func hosts(_ hosts: Set<String>, maximumBodyBytes: Int64, maximumRedirects: Int = 5) -> TransportLimits {
        let allowed = Set(hosts.map { $0.lowercased() })
        return TransportLimits(maximumRedirects: maximumRedirects, maximumBodyBytes: maximumBodyBytes) { url in
            allowed.isEmpty || allowed.contains(url.host?.lowercased() ?? "")
        }
    }

    /// True for an HTTPS URL with a host that `allows` accepts.
    public func permits(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && allows(url)
    }
}

/// A response whose body is in memory. Header names are lower case.
public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    /// Where the body came from after redirects.
    public var finalURL: URL
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], finalURL: URL, body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.finalURL = finalURL
        self.body = body
    }
}

/// A response whose body was streamed into a file, with its length and SHA-256 (lower-case hex) computed on the way.
public struct HTTPDownload: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var finalURL: URL
    public var byteCount: Int64
    public var sha256: String

    public init(status: Int, headers: [String: String] = [:], finalURL: URL, byteCount: Int64, sha256: String) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.finalURL = finalURL
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

public enum HTTPTransportError: Error, Equatable, Sendable {
    /// The first URL is not HTTPS or is refused by the limits.
    case refusedURL(String)
    /// A redirect led to a URL that is not HTTPS or is refused by the limits.
    case refusedRedirect(String)
    case tooManyRedirects
    case bodyTooLarge(limit: Int64)
    case timedOut
    case cancelled
    case transport(String)
}

/// The HTTP port. Subscriptions, the updater and the geo download fetch through it, and the meaning of a response is decided
/// by `ResponsePolicy`, so both can be tested without a network. `URLSessionTransport` is the adapter;
/// `ScriptedHTTPTransport` in PortsTestSupport is the fake.
public protocol HTTPTransport: Sendable {
    /// Any status is returned; deciding what it means is the caller's (see `ResponsePolicy`).
    func get(_ request: HTTPRequest, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPResponse
    /// Streams the body into `destination` (created owner-only, replaced if present). The file is left as written when the
    /// status is not 2xx; the caller decides.
    func download(_ request: HTTPRequest, to destination: URL, limits: TransportLimits) async throws(HTTPTransportError) -> HTTPDownload
}
