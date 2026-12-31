import Foundation

/// A JSON document as a value, so settings (opaque JSON bytes in the service) can be listed, edited and embedded in a model file.
public enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: data) } catch { throw CLIError.failure("not valid JSON") }
    }
    /// Interprets a command line value: JSON when it parses (true, 12, "x", [..], {..}), else a plain string.
    public static func fromCommandLine(_ text: String, forceString: Bool) -> JSONValue {
        if forceString { return .string(text) }
        guard let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .string(text) }
        return value
    }
    /// Strings print raw, everything else as compact JSON.
    public var compact: String {
        switch self {
        case .string(let s): return s
        default: return String(decoding: encoded(), as: UTF8.self)
        }
    }
    public func encoded(pretty: Bool = false) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    /// Flattens objects to dotted keys; arrays, scalars and empty objects are leaves.
    public func flattened(prefix: String = "") -> [(String, JSONValue)] {
        guard case .object(let o) = self else { return prefix.isEmpty ? [] : [(prefix, self)] }
        return o.keys.sorted().flatMap { key -> [(String, JSONValue)] in
            let path = prefix.isEmpty ? key : prefix + "." + key
            if case .object(let inner) = o[key]!, !inner.isEmpty { return o[key]!.flattened(prefix: path) }
            return [(path, o[key]!)]
        }
    }
    /// An exact top-level key wins over a dotted path (preference names, as in Little Snitch, are flat and may contain dots).
    public func lookup(_ key: String) -> JSONValue? {
        guard case .object(let o) = self else { return nil }
        if let direct = o[key] { return direct }
        var current: JSONValue = self
        for part in key.split(separator: ".", omittingEmptySubsequences: false) {
            guard case .object(let inner) = current, let next = inner[String(part)] else { return nil }
            current = next
        }
        return current
    }
    /// Sets or (with nil) removes a key. A dotted path creates nested objects.
    public mutating func set(_ key: String, to value: JSONValue?) {
        guard case .object(var o) = self else {
            self = .object([:])
            set(key, to: value)
            return
        }
        if o[key] != nil || !key.contains(".") {
            o[key] = value
            self = .object(o)
            return
        }
        let parts = key.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let first = parts[0]
        let rest = parts[1]
        if value == nil, o[first] == nil { return }
        var child = o[first] ?? .object([:])
        if case .object = child {} else { child = .object([:]) }
        child.set(rest, to: value)
        o[first] = child
        self = .object(o)
    }
}
