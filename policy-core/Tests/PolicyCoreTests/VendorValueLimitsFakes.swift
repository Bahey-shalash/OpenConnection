@testable import PolicyCore

extension VendorValueLimits {
    /// Only 0 (regular) and 1 (high) are user-facing. 2 to 4 only arrive in imported data.
    static func isVendorInternalPriority(_ priority: Int) -> Bool { (2...4).contains(priority) }
    /// The value that would be stored. nil means any protocol (input 0, or above 255).
    static func protocolNumber(vendorValue: UInt32) -> UInt32? { protocolNumberRange.contains(vendorValue) ? vendorValue : nil }
}
