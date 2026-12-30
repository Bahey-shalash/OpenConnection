import Foundation

/// Limits on values that arrive from imports (parity spec rows 5, 16 and 17). Original code; the numbers come from
/// the recovered enum tables and comparator, not from vendor pseudocode.
public enum VendorValueLimits {
    /// Row 5 (High for key order): Regular 0, High 1, ExtraHigh 2, Internal 3, InternalHigh 4.
    public static let priorityRange: ClosedRange<Int> = 0...4
    /// Row 17 (High): a protocol number above 255 is stored as 0, which means any protocol.
    public static let protocolNumberRange: ClosedRange<UInt32> = 1...255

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
