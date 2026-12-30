import CryptoKit
import Foundation
import DNSResolver

/// Resolver choice and encrypted-DNS settings for the DNS proxy provider. Original design.
///
/// The host app stores this as the `NEDNSProxyProviderProtocol.providerConfiguration` property list
/// and the extension parses it strictly at start. There is deliberately no built-in public resolver:
/// choosing where a user's queries go is a configuration decision, so an unconfigured proxy refuses
/// to start instead of silently picking a provider. Linked by both the extension and the host app
/// (the host needs only the dictionary encoding), hence no NetworkExtension dependency here.
public enum DNSProxySettingsError: Error, Equatable { case missing, invalid(String) }

public struct DNSProxySettings: Equatable, Sendable {
    public static let schemaVersion = 1
    public enum Source: Equatable, Sendable {
        /// Resolvers named by the user, encrypted (DoT/DoH/DoQ), with an optional SPKI pin.
        case explicit(primary: ResolverEndpoint, secondary: ResolverEndpoint?)
        /// The system's own resolvers as reported to the provider at start (unencrypted unless the
        /// system configuration itself is DoT/DoH).
        case system
    }
    public var source: Source
    /// The secondary is raced after this delay or on primary failure (default mirrors the 200 ms the
    /// vendor UI text declares; the vendor implementation was not traced).
    public var secondaryDelay: TimeInterval = 0.2
    /// Total budget for one upstream query including fallback, truncation retry and secondary.
    public var queryTimeout: TimeInterval = 5
    /// A flow with no traffic for this long is closed.
    public var flowIdleTimeout: TimeInterval = 30
    /// Largest UDP answer returned when a client advertises a bigger EDNS buffer.
    public var maximumUDPPayload: Int = 1232
    /// Of one program; twice as many in all, so that no program can take every place.
    public var maximumConcurrentFlows: Int = 256
    public var maximumQueriesInFlightPerFlow: Int = 32
    /// Report completed lookups to the policy service for hostname attribution.
    public var recordAttribution: Bool = true
    /// Domain exceptions: queries for a listed domain and its subdomains bypass the encrypted resolver (see DNSProxyRouting.swift).
    public var exceptions: [DNSExceptionRule] = []
    /// Per-profile overrides, keyed by profile id.
    public var profiles: [String: DNSProfileDNS] = [:]
    /// The profile active when these settings were written; nil when none is. The host re-saves the settings when it changes.
    public var activeProfile: String?

    public static let maximumExceptions = 1024
    public static let maximumProfiles = 256
    public static func validProfileID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7f }
    }

    /// Base route plus exceptions and profile overrides, ready for the router.
    public var routingTable: DNSRoutingTable {
        switch source {
        case .system: return DNSRoutingTable(base: .system, exceptions: exceptions, profiles: profiles)
        case .explicit(let primary, let secondary):
            return DNSRoutingTable(base: .encrypted(primary: primary, secondary: secondary), exceptions: exceptions, profiles: profiles)
        }
    }

    public init(source: Source) { self.source = source }

    private static let topKeys: Set<String> = [
        "schema", "source", "primary", "secondary", "secondaryDelayMilliseconds", "queryTimeoutMilliseconds",
        "flowIdleTimeoutSeconds", "maximumUDPPayload", "maximumConcurrentFlows", "maximumQueriesInFlightPerFlow", "recordAttribution",
        "exceptions", "profiles", "activeProfile"
    ]
    private static let endpointKeys: Set<String> = ["protocol", "host", "port", "serverName", "url", "spkiSHA256", "bootstrapAddress"]
    private static let exceptionKeys: Set<String> = ["domain", "server", "profile"]

    /// Key under which the settings dictionary travels inside `providerConfiguration` / start options.
    public static let optionsKey = "OpenConnectionDNSProxySettings"
    /// What the host assigns to `NEDNSProxyProviderProtocol.providerConfiguration`.
    public func providerConfiguration() -> [String: Any] { [Self.optionsKey: dictionary()] }
    public init(options: [String: Any]?) throws { try self.init(dictionary: options?[Self.optionsKey] as? [String: Any]) }

    // MARK: Encoding (host side)

    public func dictionary() -> [String: Any] {
        var out: [String: Any] = [
            "schema": Self.schemaVersion,
            "secondaryDelayMilliseconds": Int((secondaryDelay * 1000).rounded()),
            "queryTimeoutMilliseconds": Int((queryTimeout * 1000).rounded()),
            "flowIdleTimeoutSeconds": Int(flowIdleTimeout.rounded()),
            "maximumUDPPayload": maximumUDPPayload,
            "maximumConcurrentFlows": maximumConcurrentFlows,
            "maximumQueriesInFlightPerFlow": maximumQueriesInFlightPerFlow,
            "recordAttribution": recordAttribution
        ]
        switch source {
        case .system: out["source"] = "system"
        case .explicit(let primary, let secondary):
            out["source"] = "explicit"
            out["primary"] = Self.encode(primary)
            if let secondary { out["secondary"] = Self.encode(secondary) }
        }
        if !exceptions.isEmpty {
            out["exceptions"] = exceptions.map { rule -> [String: Any] in
                var item: [String: Any] = ["domain": rule.domain.description]
                if let server = rule.server { item["server"] = server.host }
                if let profile = rule.profile { item["profile"] = profile }
                return item
            }
        }
        if !profiles.isEmpty {
            out["profiles"] = profiles.mapValues { setting -> [String: Any] in
                switch setting {
                case .encryptionOff: return ["mode": "encryptionOff"]
                case .resolver(let primary, let secondary):
                    var item: [String: Any] = ["mode": "resolver", "primary": Self.encode(primary)]
                    if let secondary { item["secondary"] = Self.encode(secondary) }
                    return item
                }
            }
        }
        if let activeProfile { out["activeProfile"] = activeProfile }
        return out
    }
    /// The same settings as JSON (SPKI pins as base64 text), the form stored with the service settings.
    public func jsonData() throws -> Data {
        func safe(_ value: Any) -> Any {
            switch value {
            case let data as Data: return data.base64EncodedString()
            case let dictionary as [String: Any]: return dictionary.mapValues(safe)
            case let array as [Any]: return array.map(safe)
            default: return value
            }
        }
        return try JSONSerialization.data(withJSONObject: safe(dictionary()), options: [.sortedKeys])
    }
    /// Names these settings without telling them: two of them are equal exactly when the settings are. The active profile is left out, because a
    /// running proxy follows it by itself.
    public var fingerprint: String? {
        var settings = self
        settings.activeProfile = nil
        return (try? settings.jsonData()).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
    private static func encode(_ endpoint: ResolverEndpoint) -> [String: Any] {
        var out: [String: Any] = ["protocol": endpoint.kind.rawValue, "host": endpoint.host, "port": Int(endpoint.port)]
        if let name = endpoint.serverName { out["serverName"] = name }
        if let url = endpoint.url { out["url"] = url.absoluteString }
        if let pin = endpoint.spkiSHA256 { out["spkiSHA256"] = pin }
        if let bootstrap = endpoint.bootstrapAddress { out["bootstrapAddress"] = bootstrap }
        return out
    }

    // MARK: Strict decoding (extension side)

    public init(dictionary: [String: Any]?) throws {
        guard let dictionary, !dictionary.isEmpty else { throw DNSProxySettingsError.missing }
        guard Set(dictionary.keys).isSubset(of: Self.topKeys) else { throw DNSProxySettingsError.invalid("unknown key") }
        guard Self.integer(dictionary["schema"]) == Self.schemaVersion else { throw DNSProxySettingsError.invalid("unsupported schema") }
        switch dictionary["source"] as? String {
        case "system":
            guard dictionary["primary"] == nil, dictionary["secondary"] == nil else { throw DNSProxySettingsError.invalid("system source takes no resolvers") }
            source = .system
        case "explicit":
            guard let primary = dictionary["primary"] as? [String: Any] else { throw DNSProxySettingsError.invalid("primary resolver required") }
            let secondaryValue = dictionary["secondary"]
            if let secondaryValue, !(secondaryValue is [String: Any]) { throw DNSProxySettingsError.invalid("secondary resolver malformed") }
            source = .explicit(primary: try Self.decodeEncrypted(primary), secondary: try (secondaryValue as? [String: Any]).map(Self.decodeEncrypted))
        default: throw DNSProxySettingsError.invalid("source must be explicit or system")
        }
        if let value = dictionary["secondaryDelayMilliseconds"] {
            guard let ms = Self.integer(value), (0...60_000).contains(ms) else { throw DNSProxySettingsError.invalid("secondary delay") }
            secondaryDelay = TimeInterval(ms) / 1000
        }
        if let value = dictionary["queryTimeoutMilliseconds"] {
            guard let ms = Self.integer(value), (200...30_000).contains(ms) else { throw DNSProxySettingsError.invalid("query timeout") }
            queryTimeout = TimeInterval(ms) / 1000
        }
        if let value = dictionary["flowIdleTimeoutSeconds"] {
            guard let seconds = Self.integer(value), (1...600).contains(seconds) else { throw DNSProxySettingsError.invalid("flow idle timeout") }
            flowIdleTimeout = TimeInterval(seconds)
        }
        if let value = dictionary["maximumUDPPayload"] {
            guard let size = Self.integer(value), (512...4096).contains(size) else { throw DNSProxySettingsError.invalid("UDP payload") }
            maximumUDPPayload = size
        }
        if let value = dictionary["maximumConcurrentFlows"] {
            guard let count = Self.integer(value), (1...4096).contains(count) else { throw DNSProxySettingsError.invalid("flow limit") }
            maximumConcurrentFlows = count
        }
        if let value = dictionary["maximumQueriesInFlightPerFlow"] {
            guard let count = Self.integer(value), (1...256).contains(count) else { throw DNSProxySettingsError.invalid("in-flight limit") }
            maximumQueriesInFlightPerFlow = count
        }
        if let value = dictionary["recordAttribution"] {
            guard let flag = value as? Bool else { throw DNSProxySettingsError.invalid("recordAttribution") }
            recordAttribution = flag
        }
        if let value = dictionary["exceptions"] {
            guard let items = value as? [[String: Any]], items.count <= Self.maximumExceptions else { throw DNSProxySettingsError.invalid("exceptions") }
            var seen = Set<String>()
            for item in items {
                guard Set(item.keys).isSubset(of: Self.exceptionKeys), let domain = item["domain"] as? String else {
                    throw DNSProxySettingsError.invalid("exception entry")
                }
                if let server = item["server"], !(server is String) { throw DNSProxySettingsError.invalid("exception server") }
                if let profile = item["profile"], !(profile is String) { throw DNSProxySettingsError.invalid("exception profile") }
                let rule: DNSExceptionRule
                do { rule = try DNSExceptionRule(domain: domain, server: item["server"] as? String, profile: item["profile"] as? String) } catch {
                    throw DNSProxySettingsError.invalid("exception \(domain) rejected")
                }
                // Our rule: one exception per domain and profile scope, so precedence never depends on list order.
                guard seen.insert("\(rule.domain)|\(rule.profile ?? "")").inserted else { throw DNSProxySettingsError.invalid("duplicate exception") }
                exceptions.append(rule)
            }
        }
        if let value = dictionary["profiles"] {
            guard let items = value as? [String: [String: Any]], items.count <= Self.maximumProfiles else { throw DNSProxySettingsError.invalid("profiles") }
            for (id, item) in items {
                guard Self.validProfileID(id) else { throw DNSProxySettingsError.invalid("profile id") }
                switch item["mode"] as? String {
                case "encryptionOff":
                    guard item.keys.count == 1 else { throw DNSProxySettingsError.invalid("encryptionOff takes no resolvers") }
                    profiles[id] = .encryptionOff
                case "resolver":
                    guard Set(item.keys).isSubset(of: ["mode", "primary", "secondary"]), let primary = item["primary"] as? [String: Any] else {
                        throw DNSProxySettingsError.invalid("profile resolver")
                    }
                    if let second = item["secondary"], !(second is [String: Any]) { throw DNSProxySettingsError.invalid("profile secondary resolver") }
                    profiles[id] = .resolver(
                        primary: try Self.decodeEncrypted(primary), secondary: try (item["secondary"] as? [String: Any]).map(Self.decodeEncrypted))
                default: throw DNSProxySettingsError.invalid("profile mode")
                }
            }
        }
        if let value = dictionary["activeProfile"] {
            guard let id = value as? String, Self.validProfileID(id) else { throw DNSProxySettingsError.invalid("active profile") }
            activeProfile = id
        }
        guard queryTimeout > secondaryDelay else { throw DNSProxySettingsError.invalid("query timeout must exceed secondary delay") }
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double == double.rounded() && abs(double) < 1e9 ? number.intValue : nil
    }
    /// A resolver for the lookups that are encrypted. One that is not is refused, as first and as second server: the second is asked whenever the
    /// first is slow, and would show the names to the network. Only an exception names a plain server.
    private static func decodeEncrypted(_ value: [String: Any]) throws -> ResolverEndpoint {
        let endpoint = try decodeEndpoint(value)
        guard endpoint.kind != .udp, endpoint.kind != .tcp else { throw DNSProxySettingsError.invalid("resolver is not encrypted") }
        return endpoint
    }
    private static func decodeEndpoint(_ value: [String: Any]) throws -> ResolverEndpoint {
        guard Set(value.keys).isSubset(of: endpointKeys) else { throw DNSProxySettingsError.invalid("unknown resolver key") }
        guard let name = value["protocol"] as? String, let kind = ResolverProtocol(rawValue: name), let host = value["host"] as? String else {
            throw DNSProxySettingsError.invalid("resolver protocol and host required")
        }
        var port: UInt16?
        if let raw = value["port"] {
            guard let number = integer(raw), (1...65_535).contains(number) else { throw DNSProxySettingsError.invalid("resolver port") }
            port = UInt16(number)
        }
        if let raw = value["serverName"], !(raw is String) { throw DNSProxySettingsError.invalid("server name") }
        var url: URL?
        if let raw = value["url"] {
            guard let text = raw as? String, let parsed = URL(string: text) else { throw DNSProxySettingsError.invalid("resolver URL") }
            url = parsed
        }
        var pin: Data?
        if let raw = value["spkiSHA256"] {
            // Property lists carry the pin as data; the JSON form stored with the service carries it as base64 text.
            guard let data = (raw as? Data) ?? (raw as? String).flatMap({ Data(base64Encoded: $0) }) else {
                throw DNSProxySettingsError.invalid("SPKI pin must be 32 bytes of data")
            }
            pin = data
        }
        var bootstrap: String?
        if let raw = value["bootstrapAddress"] {
            guard let text = raw as? String else { throw DNSProxySettingsError.invalid("bootstrap address") }
            bootstrap = text
        }
        do {
            return try ResolverEndpoint(
                kind: kind, host: host, port: port, serverName: value["serverName"] as? String, url: url, spkiSHA256: pin, bootstrapAddress: bootstrap)
        } catch { throw DNSProxySettingsError.invalid("resolver endpoint rejected") }
    }
}
