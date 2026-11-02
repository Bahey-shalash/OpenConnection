@testable import PolicyCore

extension VendorValueLimits {
    /// Only 0 (regular) and 1 (high) are user-facing. 2 to 4 are labelled vendor-internal.
    static func isVendorInternalPriority(_ priority: Int) -> Bool { (2...4).contains(priority) }
    /// Row 17: the value the vendor would store. nil means any protocol (input 0, or above 255).
    static func protocolNumber(vendorValue: UInt32) -> UInt32? { protocolNumberRange.contains(vendorValue) ? vendorValue : nil }
}
