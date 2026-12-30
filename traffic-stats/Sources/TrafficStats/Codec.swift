import Foundation

/// Errors raised by the traffic statistics module.
public enum TrafficStatsError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case corrupt(String)
    case wrongKeyOrCorrupt
    case unsupportedVersion
    case configurationMismatch
    case io(String)
    /// The store is older than the recorded generation: an earlier copy was restored or data was removed.
    case rollbackDetected(recorded: UInt64, found: UInt64)

    /// Whether the bytes of the files are bad, so that no later try can read them. A read that failed, a store of a newer build and one
    /// with other tiers are not damage: there the files are right, and waiting or an update helps.
    public var isDamage: Bool {
        switch self {
        case .corrupt, .wrongKeyOrCorrupt: true
        case .invalidConfiguration, .unsupportedVersion, .configurationMismatch, .io, .rollbackDetected: false
        }
    }
}

/// Compact append-only byte encoder (LEB128 varints, length-prefixed UTF-8).
struct ByteWriter {
    var bytes: [UInt8] = []
    init(reserve: Int = 0) { bytes.reserveCapacity(reserve) }
    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) {
        bytes.append(UInt8(v & 0xff))
        bytes.append(UInt8(v >> 8))
    }
    mutating func uv(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            bytes.append(UInt8(v & 0x7f) | 0x80)
            v >>= 7
        }
        bytes.append(UInt8(v))
    }
    mutating func iv(_ v: Int64) { uv(UInt64(bitPattern: v)) }
    mutating func string(_ s: String) {
        let u = s.utf8
        uv(UInt64(u.count))
        bytes.append(contentsOf: u)
    }
    mutating func optString(_ s: String?) {
        if let s {
            u8(1)
            string(s)
        } else {
            u8(0)
        }
    }
    mutating func raw(_ d: [UInt8]) {
        uv(UInt64(d.count))
        bytes.append(contentsOf: d)
    }
    mutating func counters(_ c: Counters) {
        uv(c.bytesIn)
        uv(c.bytesOut)
        uv(c.connections)
        uv(c.allowed)
        uv(c.denied)
    }
}

/// Bounds-checked decoder. Every count is validated against remaining input before allocating.
struct ByteReader {
    let bytes: [UInt8]
    var pos = 0
    static let maxString = 4096
    init(_ b: [UInt8]) { bytes = b }
    var remaining: Int { bytes.count - pos }
    var atEnd: Bool { pos == bytes.count }
    mutating func u8() throws -> UInt8 {
        guard pos < bytes.count else { throw TrafficStatsError.corrupt("truncated") }
        defer { pos += 1 }
        return bytes[pos]
    }
    mutating func u16() throws -> UInt16 {
        let a = try u8()
        let b = try u8()
        return UInt16(a) | UInt16(b) << 8
    }
    mutating func uv() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let b = try u8()
            if shift == 63 && b > 1 { throw TrafficStatsError.corrupt("varint overflow") }
            result |= UInt64(b & 0x7f) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { throw TrafficStatsError.corrupt("varint overflow") }
        }
    }
    mutating func iv() throws -> Int64 { Int64(bitPattern: try uv()) }
    /// A count of items each needing at least `minBytes` of input.
    mutating func count(minBytes: Int = 1) throws -> Int {
        let n = try uv()
        guard n <= UInt64(remaining / max(minBytes, 1)) else { throw TrafficStatsError.corrupt("count exceeds input") }
        return Int(n)
    }
    mutating func string() throws -> String {
        let n = try uv()
        guard n <= UInt64(Self.maxString), Int(n) <= remaining else { throw TrafficStatsError.corrupt("bad string length") }
        let s = String(decoding: bytes[pos..<pos + Int(n)], as: UTF8.self)
        pos += Int(n)
        return s
    }
    mutating func optString() throws -> String? {
        switch try u8() {
        case 0: return nil
        case 1: return try string()
        default: throw TrafficStatsError.corrupt("bad flag")
        }
    }
    /// A presence byte: 0 or 1.
    mutating func flag() throws -> Bool {
        switch try u8() {
        case 0: return false
        case 1: return true
        default: throw TrafficStatsError.corrupt("bad flag")
        }
    }
    mutating func raw() throws -> [UInt8] {
        let n = try count()
        defer { pos += n }
        return Array(bytes[pos..<pos + n])
    }
    mutating func counters() throws -> Counters {
        Counters(bytesIn: try uv(), bytesOut: try uv(), connections: try uv(), allowed: try uv(), denied: try uv())
    }
}
