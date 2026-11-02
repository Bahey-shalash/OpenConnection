import Foundation
import PolicyCore
import PolicyWire
import DNSResolver

/// Text helpers for log entries.
enum DNSDescribe {
    static func typeName(_ type: UInt16) -> String {
        switch type {
        case 1: return "A"
        case 2: return "NS"
        case 5: return "CNAME"
        case 6: return "SOA"
        case 12: return "PTR"
        case 15: return "MX"
        case 16: return "TXT"
        case 28: return "AAAA"
        case 33: return "SRV"
        case 64: return "SVCB"
        case 65: return "HTTPS"
        case 255: return "ANY"
        default: return "TYPE\(type)"
        }
    }
    static func rcodeName(_ code: UInt16) -> String {
        switch code {
        case 0: return "NOERROR"
        case 1: return "FORMERR"
        case 2: return "SERVFAIL"
        case 3: return "NXDOMAIN"
        case 4: return "NOTIMP"
        case 5: return "REFUSED"
        default: return "RCODE\(code)"
        }
    }
    /// Dotted name; bytes that are not letters, digits, hyphen or underscore become `\DDD` so a log line cannot be forged.
    static func name(_ name: DNSName) -> String {
        if name.labels.isEmpty { return "." }
        return name.labels.map { label in
            label.map { byte -> String in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
                    ? String(UnicodeScalar(byte)) : String(format: "\\%03d", byte)
            }.joined()
        }.joined(separator: ".")
    }
    /// "A 192.0.2.1, CNAME cdn.example (+2 more)", at most four records.
    static func answers(_ message: DNSMessage) -> String? {
        guard !message.answers.isEmpty else { return nil }
        var parts: [String] = []
        for record in message.answers.prefix(4) {
            switch record.value {
            case .address(let address): parts.append("\(typeName(record.type)) \(address)")
            case .cname(let target): parts.append("CNAME \(Self.name(target))")
            default: parts.append(typeName(record.type))
            }
        }
        let extra = message.answers.count - parts.count
        return parts.joined(separator: ", ") + (extra > 0 ? " (+\(extra) more)" : "")
    }
    static func endpoint(_ endpoint: ResolverEndpoint) -> String {
        if endpoint.kind == .https, let url = endpoint.url { return url.absoluteString }
        return endpoint.host.contains(":") ? "[\(endpoint.host)]:\(endpoint.port)" : "\(endpoint.host):\(endpoint.port)"
    }
    /// Failure category without any system error text.
    static func failure(_ error: any Error) -> (outcome: DNSLogOutcome, message: String) {
        if let routing = error as? DNSRoutingError, routing == .noSystemResolver { return (.noResolver, "no system resolver available") }
        guard let resolver = error as? ResolverError else { return (.serverFailure, "resolver failure") }
        switch resolver {
        case .timeout: return (.timeout, "resolver timed out")
        case .responseMismatch, .truncatedResponse, .invalidFrame, .oversizedMessage, .contentType: return (.serverFailure, "invalid answer from the resolver")
        case .invalidCertificate, .trustFailure, .pinMismatch: return (.serverFailure, "resolver authentication failed")
        case .httpStatus(let status): return (.serverFailure, "HTTP status \(status)")
        case .allResolversFailed: return (.serverFailure, "all resolvers failed")
        case .invalidEndpoint: return (.noResolver, "resolver configuration invalid")
        case .redirectDenied: return (.serverFailure, "redirect refused")
        case .transport, .invalidQuery, .cancelled: return (.serverFailure, "resolver unreachable")
        }
    }
}
