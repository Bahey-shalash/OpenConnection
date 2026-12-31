import Foundation

// The parts of a DoH exchange that do not depend on the HTTP version: where the request goes and what a response must look like.
// The sans-I/O sessions that carry it (HTTP2Wire.swift, HTTP1Wire.swift) only turn bytes into bytes; the connection driver in
// HTTPSBootstrap.swift owns sockets, deadlines and trust. They exist so the DoH bootstrap path can connect to a numeric address
// through Network.framework while the TLS handshake and the HTTP authority use the URL's host name, which URLSession cannot do.
// Original code.

extension URL {
    /// Without the `{?dns}` or `{&dns}` of an RFC 8484 URI template, which resolvers are published with and a POST expands to nothing.
    var withoutDNSTemplate: URL {
        let variable = "(\\{|%7B)(\\?|&)dns(\\}|%7D)"
        let text = absoluteString.replacingOccurrences(
            of: variable, with: "", options: [.regularExpression, .caseInsensitive])
        return text == absoluteString ? self : URL(string: text) ?? self
    }
}

struct DoHRequestTarget: Equatable, Sendable {
    /// Host name as written in the URL, plus `:port` when it is not 443. Used for `:authority` and `Host`.
    let authority: String
    /// Origin-form request target: path plus optional query.
    let pathAndQuery: String

    init(url: URL) throws {
        guard let parts = URLComponents(url: url.withoutDNSTemplate, resolvingAgainstBaseURL: false), url.scheme?.lowercased() == "https",
            let host = url.host, !host.isEmpty
        else { throw ResolverError.invalidEndpoint }
        let port = parts.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        authority = (host.contains(":") ? "[\(host.lowercased())]" : host.lowercased()) + port
        var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { path += "?" + query }
        guard path.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { throw ResolverError.invalidEndpoint }
        pathAndQuery = path
    }
}

/// Shared response policy, identical to the URLSession path: 2xx only, no redirects, exact DNS media type, 65535 bytes at most.
enum DoHResponseValidation {
    static let maximumBody = 65_535
    static func body(status: Int, contentType: String?, contentLength: Int?, body: Data) throws -> Data {
        if (300...399).contains(status) { throw ResolverError.redirectDenied }
        guard (200...299).contains(status) else { throw ResolverError.httpStatus(status) }
        guard contentType?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == "application/dns-message" else { throw ResolverError.contentType }
        if let contentLength {
            guard contentLength <= maximumBody else { throw ResolverError.oversizedMessage }
            guard contentLength == body.count else { throw ResolverError.transport("HTTP content length does not match body") }
        }
        guard body.count <= maximumBody else { throw ResolverError.oversizedMessage }
        return body
    }
}
