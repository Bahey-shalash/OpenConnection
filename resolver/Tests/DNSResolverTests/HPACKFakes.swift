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
