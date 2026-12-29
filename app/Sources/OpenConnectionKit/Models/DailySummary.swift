import Foundation

/// 24-hour numbers that Home, the Blocking page and the menu bar panel show.
public struct DailySummary: Equatable, Sendable {
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public var denied: Int = 0
    public var blocked: Int = 0
    public init() {}
}
