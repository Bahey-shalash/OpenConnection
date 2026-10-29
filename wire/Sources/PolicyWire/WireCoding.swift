import Foundation

// The one coder pair of the XPC contract (CC-SVC-06). Original design.
//
// Every payload between the app, the command line tool, the daemon and the system extensions is JSON built with
// `WireCoding`: sorted keys, ISO 8601 dates in whole seconds. That holds for all three roles (agent, provider, lifecycle)
// and for the pushes. The service's state and code-requirement stores are written with the same coders, so their files on
// disk did not change when the first agent calls and the provider's flow, report and DNS observation moved to it from a
// plain `JSONEncoder` (seconds since 2001). The processes ship together, so both ends of a call always agree.

public enum WireCoding {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Schema versions of the request families. Every request payload carries its family's version in `version`; a request
/// written before the field existed has no key and decodes as `initial`. A service reads every version it knows.
public enum WireVersion {
    public static let initial = 1
    /// `AgentRPC` requests. 2: the field exists and the first four calls use `WireCoding`.
    public static let agent = 2
    /// `ProviderRPC` requests. 2: the field exists and flows, reports and DNS observations use `WireCoding`.
    public static let provider = 2
    /// `LifecycleRPC` batches. 2: the field exists.
    public static let lifecycle = 2
}

/// The `version` field of a request: a plain number on the wire. A payload without the key decodes as `WireVersion.initial`
/// (see the `KeyedDecodingContainer` overload below, which the synthesized `init(from:)` picks).
@propertyWrapper public struct RequestVersion: Codable, Hashable, Sendable {
    public var wrappedValue: Int
    public init(wrappedValue: Int) { self.wrappedValue = wrappedValue }
    public init(from decoder: any Decoder) throws { wrappedValue = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    public func decode(_ type: RequestVersion.Type, forKey key: Key) throws -> RequestVersion {
        try decodeIfPresent(type, forKey: key) ?? RequestVersion(wrappedValue: WireVersion.initial)
    }
}

/// A closed vocabulary that crosses the wire as a string (CC-SVC-07). The encoded text of each known value is fixed. A value
/// this build does not know decodes as `unknown` with its text kept, so a newer peer never makes a whole payload undecodable,
/// and it encodes back unchanged.
public protocol WireVocabulary: Codable, Hashable, Sendable {
    /// Every value except `unknown`.
    static var known: [Self] { get }
    static func unknown(_ text: String) -> Self
    var rawValue: String { get }
}

extension WireVocabulary {
    public init(rawValue: String) { self = Self.known.first { $0.rawValue == rawValue } ?? .unknown(rawValue) }
    public init(from decoder: any Decoder) throws { self.init(rawValue: try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
