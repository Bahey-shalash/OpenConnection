import Foundation
import HTTPTransport

public struct NetworkLimits: Sendable {
    public var maxFeedBytes = 1_048_576
    public var maxDownloadBytes: Int64 = 512 * 1024 * 1024
    public init() {}
}

/// The updater's rules for what an answer from the update host means. The network itself is the injected `HTTPTransport`, which
/// enforces HTTPS, the allowed-host set on the first URL and on every redirect, and the body cap; this type decides what a status,
/// a size and a hash mean, and maps the transport's failures onto `UpdateError`.
struct HTTPSClient {
    let transport: any HTTPTransport
    let allowedHosts: Set<String>
    let limits: NetworkLimits

    /// A feed is small: two minutes in total is generous.
    private static let feedTimeout: TimeInterval = 120
    /// A download of the capped size over a slow link: an hour in total, each wait for bytes still ends after 30 seconds.
    private static let downloadTimeout: TimeInterval = 3600

    private func request(_ url: URL, totalTimeout: TimeInterval) throws -> HTTPRequest {
        try URLPolicy.requireAllowed(url, hosts: allowedHosts)
        return HTTPRequest(url: url, timeout: 30, totalTimeout: totalTimeout)
    }

    private func transportLimits(maximumBodyBytes: Int64) -> TransportLimits {
        TransportLimits.hosts(allowedHosts, maximumBodyBytes: maximumBodyBytes)
    }

    func fetchFeed(_ url: URL) async throws -> Data {
        let request = try request(url, totalTimeout: Self.feedTimeout)
        let response: HTTPResponse
        do { response = try await transport.get(request, limits: transportLimits(maximumBodyBytes: Int64(limits.maxFeedBytes))) } catch {
            throw mapped(error, bodyTooLarge: { UpdateError.feedTooLarge(Int($0)) })
        }
        try check(status: response.status, headers: response.headers, finalURL: response.finalURL)
        return response.body
    }

    /// Streams into `destination`, hashing as it goes, aborting as soon as the limit is crossed.
    func download(_ url: URL, to destination: URL, expectedSize: Int64, expectedSHA256: String) async throws {
        let limit = min(expectedSize, limits.maxDownloadBytes)
        let request = try request(url, totalTimeout: Self.downloadTimeout)
        let download: HTTPDownload
        do { download = try await transport.download(request, to: destination, limits: transportLimits(maximumBodyBytes: limit)) } catch {
            throw mapped(error, bodyTooLarge: { UpdateError.oversize(limit: $0) })
        }
        try check(status: download.status, headers: download.headers, finalURL: download.finalURL)
        guard download.byteCount == expectedSize else { throw UpdateError.sizeMismatch(expected: expectedSize, actual: download.byteCount) }
        guard download.sha256 == expectedSHA256.lowercased() else { throw UpdateError.hashMismatch }
    }

    /// Only a 200 is an answer. The update client never sends validators, so a 304 is as unexpected as any other status.
    private func check(status: Int, headers: [String: String], finalURL: URL) throws {
        do { _ = try ResponsePolicy().evaluate(status: status, headers: headers, conditional: false) } catch {
            switch error {
            case .status(let code): throw UpdateError.httpStatus(code)
            case .unexpectedNotModified: throw UpdateError.httpStatus(304)
            case .contentType: throw UpdateError.httpStatus(status)
            }
        }
        try URLPolicy.requireAllowed(finalURL, hosts: allowedHosts)
    }

    /// The transport's refusals read as the URL rules they come from; a cancelled exchange stays a `CancellationError`.
    private func mapped(_ failure: HTTPTransportError, bodyTooLarge: (Int64) -> UpdateError) -> Error {
        switch failure {
        case .refusedURL(let text), .refusedRedirect(let text):
            guard let url = URL(string: text) else { return UpdateError.insecureURL(text) }
            do { try URLPolicy.requireAllowed(url, hosts: allowedHosts) } catch { return error }
            return UpdateError.disallowedHost(url.host ?? text)
        case .bodyTooLarge(let limit): return bodyTooLarge(limit)
        case .tooManyRedirects: return UpdateError.network("too many redirects")
        case .timedOut: return UpdateError.network("the request timed out")
        case .cancelled: return CancellationError()
        case .transport(let message): return UpdateError.network(message)
        }
    }
}
