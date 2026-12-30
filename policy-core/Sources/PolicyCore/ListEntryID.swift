import CryptoKit

/// The ID of a blocklist entry (`RuleIdentity.listEntry`) as the 78 bits it stands for, so that a list keeps ten bytes an entry for it.
struct ListEntryID: Hashable, Sendable {
    let high: UInt64
    /// The last 14 bits.
    let low: UInt16

    init(high: UInt64, low: UInt16) {
        self.high = high
        self.low = low
    }
    init(groupID: String, kind: RuleIdentity.ListEntryKind, value: UnsafeRawBufferPointer) {
        var hash = SHA256()
        var seed = "\(groupID)\0\(kind.rawValue)\0"
        seed.withUTF8 { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        hash.update(bufferPointer: value)
        (high, low) = hash.finalize().withUnsafeBytes { digest in
            // Ten characters from the first eight bytes, three from the next four: the last four bits of the eighth byte are not used.
            let first = UInt64(bigEndian: digest.loadUnaligned(as: UInt64.self))
            let next = UInt32(bigEndian: digest.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let bits = UInt64(next >> 14)
            return (first & ~15 | bits >> 14, UInt16(truncatingIfNeeded: bits & 0x3FFF))
        }
    }
    /// Nil for text that is no such ID, exactly as `text` writes it.
    init?(_ text: some Collection<UInt8>) {
        guard text.count == Self.length, text.starts(with: Self.prefix) else { return nil }
        var bits: UInt64 = 0
        var tail: UInt64 = 0
        for (index, byte) in text.dropFirst(Self.prefix.count).enumerated() {
            let value = Self.values[Int(byte)]
            guard value < 64 else { return nil }
            if index < 10 { bits = bits << 6 | UInt64(value) } else { tail = tail << 6 | UInt64(value) }
        }
        self.init(high: bits << 4 | tail >> 14, low: UInt16(tail & 0x3FFF))
    }
    var text: String {
        String(unsafeUninitializedCapacity: Self.length) { buffer in
            buffer[0] = Self.prefix[0]
            buffer[1] = Self.prefix[1]
            let head = high >> 4
            let tail = (high & 15) << 14 | UInt64(low)
            for index in 0..<10 { buffer[2 + index] = Self.alphabet[Int(head >> UInt64(54 - 6 * index) & 63)] }
            for index in 0..<3 { buffer[12 + index] = Self.alphabet[Int(tail >> UInt64(12 - 6 * index) & 63)] }
            return Self.length
        }
    }

    static let length = 15
    private static let prefix = Array("b-".utf8)
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
    private static let values: [UInt8] = {
        var values = [UInt8](repeating: 255, count: 256)
        for (value, byte) in alphabet.enumerated() { values[Int(byte)] = UInt8(value) }
        return values
    }()
}
