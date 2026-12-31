import Foundation

@testable import PolicyCore

extension LifetimeKind {
    /// True if one of the alert or Settings menus can create this lifetime. False for `untilLogin` (stored
    /// value 3, never offered) and for `once` (offered by the alert, but it creates no stored rule).
    var isOfferedByVendorMenus: Bool { self != .untilLogin && self != .once }
    /// False for `once`, which only OpenConnection has.
    var isVendorLifetime: Bool { self != .once }
}

extension LifetimeOption {
    /// False for Once: the connection is answered without creating a rule.
    var createsStoredRule: Bool { self != .once }
}
