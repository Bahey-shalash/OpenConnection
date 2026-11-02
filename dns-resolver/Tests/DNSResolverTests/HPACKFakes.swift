@testable import DNSResolver

/// The bytes of a hexadecimal string, ignoring everything that is not a hex digit.
func hexBytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var pending: UInt8?
    for scalar in hex.utf8 {
        guard let nibble = UInt8(String(UnicodeScalar(scalar)), radix: 16) else { continue }
        if let high = pending {
            out.append(high << 4 | nibble)
            pending = nil
        } else {
            pending = nibble
        }
    }
    return out
}

extension HPACKHuffman {
    /// The Huffman code of RFC 7541 appendix B for these bytes, padded with the end-of-string prefix.
    static func encode(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var accumulator: UInt64 = 0
        var count = 0
        for byte in bytes {
            let entry = codes[Int(byte)]
            accumulator = accumulator << UInt64(entry.bits) | UInt64(entry.code)
            count += Int(entry.bits)
            while count >= 8 {
                out.append(UInt8((accumulator >> UInt64(count - 8)) & 0xff))
                count -= 8
            }
            accumulator &= (UInt64(1) << UInt64(count)) - 1
        }
        if count > 0 { out.append(UInt8(((accumulator << UInt64(8 - count)) | ((UInt64(1) << UInt64(8 - count)) - 1)) & 0xff)) }
        return out
    }
}
