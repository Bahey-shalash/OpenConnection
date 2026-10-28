import Foundation

/// Limits on values that arrive from imports (parity spec rows 5, 16 and 17). Original code; the numbers come from
/// the recovered enum tables and comparator, not from vendor pseudocode.
public enum VendorValueLimits {
    /// Row 5 (High for key order): Regular 0, High 1, ExtraHigh 2, Internal 3, InternalHigh 4.
    public static let priorityRange: ClosedRange<Int> = 0...4
    /// Only 0 (regular) and 1 (high) are user-facing. 2 to 4 are labelled vendor-internal.
    public static let userFacingPriorityRange: ClosedRange<Int> = 0...1
    public static func isVendorInternalPriority(_ priority: Int) -> Bool { (2...4).contains(priority) }
    /// Row 17 (High): a protocol number above 255 is stored as 0, which means any protocol.
    public static let protocolNumberRange: ClosedRange<UInt32> = 1...255

    /// Row 16 (High for Both): vendor direction 0 is incoming, 1 outgoing and 2 both. Both maps to nil, which
    /// this model already reads as "incoming and outgoing". Any other value throws.
    public static func direction(vendorValue: Int) throws -> Direction? {
        switch vendorValue {
        case 0: return .incoming
        case 1: return .outgoing
        case 2: return nil
        default: throw PolicyError.invalid("Direction \(vendorValue) is not incoming (0), outgoing (1) or both (2)")
        }
    }

    /// Row 17: the value the vendor would store. nil means any protocol (input 0, or above 255).
    public static func protocolNumber(vendorValue: UInt32) -> UInt32? { protocolNumberRange.contains(vendorValue) ? vendorValue : nil }

    /// Rejects an imported rule whose priority or protocol number the vendor model cannot hold.
    /// A protocol above 255 is rejected rather than widened to "any", so the loss is visible.
    public static func validateImported(_ rule: Rule) throws {
        if let priority = rule.priority, !priorityRange.contains(priority) {
            throw PolicyError.invalid(
                "Priority \(priority) is outside the vendor range \(priorityRange.lowerBound)...\(priorityRange.upperBound) for \(rule.id)")
        }
        if let number = rule.protocolNumber, !protocolNumberRange.contains(number) {
            throw PolicyError.invalid("Protocol number \(number) is outside 1...255 for \(rule.id); the vendor would treat it as any protocol")
        }
    }
}
