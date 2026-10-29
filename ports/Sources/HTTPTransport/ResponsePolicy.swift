import Foundation

/// What counts as an acceptable answer from a list, update or database host. It is pure, so every rule has a table test.
public struct ResponsePolicy: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case content
        case notModified
    }

    public enum Rejection: Error, Sendable, Equatable {
        case status(Int)
        /// A 304 answer to a request that sent no `If-None-Match` or `If-Modified-Since`.
        case unexpectedNotModified
        /// The media type is not one the caller accepts (nil when the header is missing).
        case contentType(String?)
    }

    /// Accepted media types in lower case, without parameters. Nil accepts any type, including none.
    public var contentTypes: Set<String>?

    public init(contentTypes: Set<String>? = nil) { self.contentTypes = contentTypes.map { Set($0.map { $0.lowercased() }) } }

    /// 200 is content and 304 is "not modified" only when the request was conditional. Every other status is refused.
    public func evaluate(status: Int, headers: [String: String], conditional: Bool) throws(Rejection) -> Verdict {
        switch status {
        case 304:
            guard conditional else { throw .unexpectedNotModified }
            return .notModified
        case 200:
            if let contentTypes {
                let mediaType = Self.mediaType(headers.first { $0.key.lowercased() == "content-type" }?.value)
                guard let mediaType, contentTypes.contains(mediaType) else { throw .contentType(mediaType) }
            }
            return .content
        default:
            throw .status(status)
        }
    }

    public func evaluate(_ response: HTTPResponse, conditional: Bool) throws(Rejection) -> Verdict {
        try evaluate(status: response.status, headers: response.headers, conditional: conditional)
    }

    /// `text/plain; charset=utf-8` → `text/plain`.
    static func mediaType(_ header: String?) -> String? {
        guard let header else { return nil }
        let type = header.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return type.isEmpty ? nil : type
    }
}
