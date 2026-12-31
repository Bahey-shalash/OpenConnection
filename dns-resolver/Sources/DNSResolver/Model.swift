import Foundation
import PolicyCore
import Network

public enum ResolverError: Error, Equatable, Sendable {
    case invalidEndpoint, invalidQuery, responseMismatch, truncatedResponse, invalidFrame, oversizedMessage, timeout, cancelled, transport(String), httpStatus(
        Int), contentType, redirectDenied, allResolversFailed, invalidCertificate, trustFailure, pinMismatch
}
public enum ResolverProtocol: String, Codable, Sendable { case udp, tcp, tls, https, quic }
public struct ResolverEndpoint: Codable, Equatable, Sendable {
    public let kind: ResolverProtocol
    public let host: String
    public let port: UInt16
    public let serverName: String?
    public let url: URL?
    public let spkiSHA256: Data?
    /// DoH only: numeric IP address to connect to instead of resolving the URL's host name. The TLS handshake,
    /// certificate validation, HTTP `Host`/`:authority` and any SPKI pin still use the URL's host name.
    public let bootstrapAddress: String?
    public init(
        kind: ResolverProtocol, host: String, port: UInt16? = nil, serverName: String? = nil, url: URL? = nil, spkiSHA256: Data? = nil,
        bootstrapAddress: String? = nil
    ) throws {
        if let pin = spkiSHA256 { guard pin.count == 32, [.tls, .https, .quic].contains(kind) else { throw ResolverError.invalidEndpoint } }
        guard Self.validHost(host) else { throw ResolverError.invalidEndpoint }
        let selectedPort = port ?? (kind == .tls || kind == .quic ? 853 : kind == .https ? 443 : 53)
        guard selectedPort > 0 else { throw ResolverError.invalidEndpoint }
        if kind == .https {
            guard serverName == nil || serverName?.lowercased() == host.lowercased() else { throw ResolverError.invalidEndpoint }
            guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
                // URLComponents keeps the brackets of an IPv6 address; the host is written without them, as `URL.host` gives it.
                parts.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) == host.lowercased(), parts.user == nil,
                parts.password == nil, parts.fragment == nil,
                (parts.port ?? 443) == Int(selectedPort)
            else { throw ResolverError.invalidEndpoint }
        } else if url != nil {
            throw ResolverError.invalidEndpoint
        }
        if kind == .udp || kind == .tcp { guard serverName == nil else { throw ResolverError.invalidEndpoint } }
        if let serverName { guard Self.validHost(serverName) else { throw ResolverError.invalidEndpoint } }
        if let bootstrapAddress {
            // A bootstrap address replaces name resolution, so it only makes sense for a DoH URL given by name
            // (DoT/DoQ take the numeric address as `host` plus an authenticated `serverName`).
            guard kind == .https, IPv4Address(bootstrapAddress) != nil || IPv6Address(bootstrapAddress) != nil,
                IPv4Address(host) == nil, IPv6Address(host) == nil
            else { throw ResolverError.invalidEndpoint }
        }
        self.kind = kind
        self.host = host
        self.port = selectedPort
        self.serverName = serverName
        self.url = url
        self.spkiSHA256 = spkiSHA256
        self.bootstrapAddress = bootstrapAddress
    }
    public func validate() throws {
        _ = try Self(kind: kind, host: host, port: port, serverName: serverName, url: url, spkiSHA256: spkiSHA256, bootstrapAddress: bootstrapAddress)
    }
    private static func validHost(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 253 else { return false }
        if IPv4Address(value) != nil || IPv6Address(value) != nil { return true }
        let name = value.hasSuffix(".") ? String(value.dropLast()) : value
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }
    }
}
/// Exact message bytes at the selected upstream transport boundary (no TCP/QUIC length prefix).
public struct DNSWireExchange: Sendable {
    public let endpoint: ResolverEndpoint
    public let query: Data
    public let response: Data
}
public struct DNSExchangeEvidence: Sendable {
    /// App-facing response with the original query ID restored when wire ID was zeroed.
    public let response: Data
    public let attempts: [DNSWireExchange]
}
public protocol DNSExchangeTransport: Sendable {
    func exchange(_ query: Data, endpoint: ResolverEndpoint, timeout: TimeInterval) async throws -> Data
}
public enum DNSValidation {
    @discardableResult public static func query(_ data: Data) throws -> DNSMessage {
        guard let message = try? DNSWireParser.parse(data), !message.isResponse, message.opcode == 0, !message.isTruncated,
            message.questions.count == 1, ![UInt16(251), 252].contains(message.questions[0].type), message.answers.isEmpty, message.authorities.isEmpty,
            message.additionals.allSatisfy({ $0.type == 41 })
        else { throw ResolverError.invalidQuery }
        return message
    }
    @discardableResult public static func response(_ data: Data, for queryData: Data, permitTruncated: Bool = false) throws -> DNSMessage {
        let request = try query(queryData)
        guard let response = try? DNSWireParser.parse(data), response.isResponse, response.opcode == request.opcode,
            response.transactionID == request.transactionID, response.questions == request.questions
        else { throw ResolverError.responseMismatch }
        if response.isTruncated && !permitTruncated { throw ResolverError.truncatedResponse }
        return response
    }
    /// Whether `data` is the answer to this query, marked as cut short. Its header and question say so; what follows is not read, because a
    /// server may cut inside a record.
    static func isTruncatedAnswer(_ data: Data, for queryData: Data) -> Bool {
        let query = Data(queryData)
        var end = 12
        while end < query.count, query[end] != 0 { end += Int(query[end]) + 1 }
        end += 5  // the root label, the type and the class
        guard end <= query.count, data.count >= end else { return false }
        var head = Data(data.prefix(end))
        head.replaceSubrange(6..<12, with: Data(count: 6))
        return (try? response(head, for: query, permitTruncated: true))?.isTruncated == true
    }
    static func timeout(_ value: TimeInterval) throws { guard value.isFinite, value > 0, value <= 60 else { throw ResolverError.timeout } }
}

/// DNS stream framing, excluding application parsing. A single query/response is used per connection.
public struct DNSFrameDecoder: Sendable {
    private var storage = Data()
    public init() {}
    public mutating func append(_ data: Data, complete: Bool, requireFIN: Bool = false) throws -> Data? {
        guard storage.count + data.count <= 65_537 else { throw ResolverError.oversizedMessage }
        storage.append(data)
        guard storage.count >= 2 else {
            if complete { throw ResolverError.invalidFrame }
            return nil
        }
        let count = Int(storage[0]) << 8 | Int(storage[1])
        guard count >= 12 else { throw ResolverError.invalidFrame }
        guard storage.count <= count + 2 else { throw ResolverError.invalidFrame }
        if complete && storage.count != count + 2 { throw ResolverError.invalidFrame }
        guard storage.count == count + 2, !requireFIN || complete else { return nil }
        return Data(storage.dropFirst(2))
    }
    public static func encode(_ data: Data) throws -> Data {
        guard data.count >= 12, data.count <= 65_535 else { throw ResolverError.oversizedMessage }
        return Data([UInt8(data.count >> 8), UInt8(data.count & 255)]) + data
    }
}
