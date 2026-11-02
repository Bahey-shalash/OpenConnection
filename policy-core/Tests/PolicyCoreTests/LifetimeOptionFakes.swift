import Foundation

@testable import PolicyCore

extension LifetimeKind {
    /// True if one of the vendor's alert or Settings menus can create this lifetime. False for `untilLogin` (stored
    /// value 3, never offered) and for `once` (offered by the alert, but it creates no stored rule).
    var isOfferedByVendorMenus: Bool { self != .untilLogin && self != .once }
    /// False for `once`, which exists only in this clone.
    var isVendorLifetime: Bool { self != .once }
}

extension LifetimeOption {
    /// False for Once: the vendor answers the connection without creating a rule.
    var createsStoredRule: Bool { self != .once }
}

extension LifetimeLedger {
    /// The earliest deadline among untilDate rules: when the vendor's expiry timer would fire next.
    static func nextExpiry(_ rules: [Rule]) -> Date? { rules.compactMap { $0.lifetime?.kind == .untilDate ? $0.lifetime?.deadline : nil }.min() }
}

extension PolicyEngine {
    /// The earliest deadline among untilDate rules.
    var nextExpiry: Date? { LifetimeLedger.nextExpiry(compiled.policy.rules) }
}
