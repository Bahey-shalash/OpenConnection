import Foundation
import Network
import DNSResolver

// DNS exceptions and per-profile resolver settings for the DNS proxy: the settings-facing model and the pure routing
// policy. No NetworkExtension, PolicyCore or I/O dependency; the host app links this module for DNSProxySettings.swift. The router
// that applies it is in DNSProxyRouting.swift. Original design.
//
// Vendor evidence (installed UI strings, private research notes and the public docs summarised in
// private research notes): "Add Exception for Domain..." sends connections to a domain
// unencrypted to an optional DNS server IP, defaulting to the system DNS when blank; an exception applies to one
// profile or to all profiles; "Disable in Profile" turns DNS encryption off while that profile is active; the
// dashboard has an "Exception Resolver" for those unencrypted requests. Matching semantics, precedence between
// exceptions and profiles, and everything marked "our choice" below are NOT recovered from the vendor.

/// A DNS name as a list of lower-case ASCII labels (left to right). Our choice: an exception for `example.com` also
/// covers every subdomain, like the product's domain rules; `notexample.com` is not covered (label boundary).
public struct DNSDomain: Hashable, Sendable, CustomStringConvertible {
    public let labels: [String]
    public var description: String { labels.joined(separator: ".") }

    /// Accepts letters, digits, hyphen and underscore labels, one trailing dot, at most 253 characters. Internationalised
    /// names must be given in their ASCII (punycode) form. Our choice: single-label names such as `lan` are allowed,
    /// because private suffixes are the typical reason for an exception.
    public init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, value.utf8.count <= 253 else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false).map { String($0).lowercased() }
        for part in parts {
            guard !part.isEmpty, part.utf8.count <= 63, part.first != "-", part.last != "-",
                part.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { return nil }
        }
        labels = parts
    }
    /// From the question name of a DNS message. Case is folded, so 0x20 randomisation does not change the match.
    public init(wireLabels: [Data]) {
        labels = wireLabels.map { String(decoding: $0.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self) }
    }
    /// True when `other` is this domain or one of its subdomains.
    public func covers(_ other: DNSDomain) -> Bool {
        other.labels.count >= labels.count && Array(other.labels.suffix(labels.count)) == labels
    }
}

/// One domain exception. `server == nil` means the system (network-provided) resolver; otherwise the plain UDP/TCP
/// server at that address (port 53). `profile == nil` is "Effective in All Profiles".
public struct DNSExceptionRule: Equatable, Sendable {
    public let domain: DNSDomain
    public let server: ResolverEndpoint?
    public let profile: String?

    public enum RuleError: Error, Equatable { case invalidDomain, invalidServer, invalidProfile }
    public init(domain: String, server: String? = nil, profile: String? = nil) throws {
        guard let parsed = DNSDomain(domain) else { throw RuleError.invalidDomain }
        self.domain = parsed
        if let server {
            guard IPv4Address(server) != nil || IPv6Address(server) != nil, let endpoint = try? ResolverEndpoint(kind: .udp, host: server) else {
                throw RuleError.invalidServer
            }
            self.server = endpoint
        } else {
            self.server = nil
        }
        if let profile { guard DNSProxySettings.validProfileID(profile) else { throw RuleError.invalidProfile } }
        self.profile = profile
    }
}

/// What an active profile does to DNS. Vendor evidence covers only `.encryptionOff` ("Disable in Profile");
/// `.resolver` (a profile with its own resolver) is our extension.
public enum DNSProfileDNS: Equatable, Sendable {
    case encryptionOff
    case resolver(primary: ResolverEndpoint, secondary: ResolverEndpoint?)
}

public enum DNSRouteTarget: Equatable, Sendable {
    /// The user's encrypted (or explicitly configured) resolvers.
    case encrypted(primary: ResolverEndpoint, secondary: ResolverEndpoint?)
    /// The resolvers the OS reported for the current network, unencrypted unless the system configuration itself is DoT/DoH.
    case system
    /// The unencrypted server named by an exception.
    case plain(ResolverEndpoint)
}
public enum DNSRouteReason: Equatable, Sendable {
    case exception(domain: String, profile: String?)
    case profile(String)
    case base
}
public struct DNSRouteDecision: Equatable, Sendable {
    public let target: DNSRouteTarget
    public let reason: DNSRouteReason
}

/// Pure routing policy. Our precedence, from most to least specific:
/// 1. an exception whose domain covers the name and whose profile scope matches (all profiles, or the active one).
///    The longest matching domain wins; at equal length a profile-specific exception beats an all-profiles one.
///    An exception never falls back to the encrypted resolver, so a private name is not leaked to a public resolver.
/// 2. the active profile's own setting (encryption off, or its own resolver).
/// 3. the base resolver configuration.
public struct DNSRoutingTable: Equatable, Sendable {
    public var base: DNSRouteTarget
    public var exceptions: [DNSExceptionRule] = []
    public var profiles: [String: DNSProfileDNS] = [:]

    public init(base: DNSRouteTarget, exceptions: [DNSExceptionRule] = [], profiles: [String: DNSProfileDNS] = [:]) {
        self.base = base
        self.exceptions = exceptions
        self.profiles = profiles
    }

    public func decide(name: DNSDomain, activeProfile: String?) -> DNSRouteDecision {
        var best: DNSExceptionRule?
        for rule in exceptions where rule.domain.covers(name) && (rule.profile == nil || rule.profile == activeProfile) {
            guard let current = best else {
                best = rule
                continue
            }
            if rule.domain.labels.count > current.domain.labels.count
                || (rule.domain.labels.count == current.domain.labels.count && rule.profile != nil && current.profile == nil)
            {
                best = rule
            }
        }
        if let rule = best {
            return DNSRouteDecision(
                target: rule.server.map(DNSRouteTarget.plain) ?? .system, reason: .exception(domain: rule.domain.description, profile: rule.profile))
        }
        if let id = activeProfile, let setting = profiles[id] {
            switch setting {
            case .encryptionOff: return DNSRouteDecision(target: .system, reason: .profile(id))
            case .resolver(let primary, let secondary):
                return DNSRouteDecision(target: .encrypted(primary: primary, secondary: secondary), reason: .profile(id))
            }
        }
        return DNSRouteDecision(target: base, reason: .base)
    }
}
