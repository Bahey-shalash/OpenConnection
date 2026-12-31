import Foundation

/// Limits on values that arrive from imports, the ones Little Snitch's formats have.
public enum VendorValueLimits {
    /// Regular 0, High 1, ExtraHigh 2, Internal 3, InternalHigh 4.
    public static let priorityRange: ClosedRange<Int> = 0...4
    /// A protocol number above 255 would be stored as 0, which means any protocol.
    public static let protocolNumberRange: ClosedRange<UInt32> = 1...255

    /// Rejects an imported rule whose priority or protocol number is outside these limits.
    /// A protocol above 255 is rejected rather than widened to "any", so the loss is visible.
    public static func validateImported(_ rule: Rule) throws {
        if let priority = rule.priority, !priorityRange.contains(priority) {
            throw PolicyError.invalid(
                "Priority \(priority) is outside Little Snitch's range \(priorityRange.lowerBound)...\(priorityRange.upperBound) for \(rule.id)")
        }
        if let number = rule.protocolNumber, !protocolNumberRange.contains(number) {
            throw PolicyError.invalid("Protocol number \(number) is outside 1...255 for \(rule.id); Little Snitch would treat it as any protocol")
        }
    }
}
