@testable import OpenConnectionKit

/// A registrar that records what was registered and refuses the actions it is told to, for the hot key suites.
@MainActor final class FakeHotKeyRegistrar: HotKeyRegistering {
    var registered: [HotKeyAction: HotKeyCombo] = [:]
    var refuse: Set<HotKeyAction> = []
    var onTrigger: ((HotKeyAction) -> Void)?
    func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool {
        if refuse.contains(action) { return false }
        registered[action] = combo
        return true
    }
    func unregister(_ action: HotKeyAction) { registered.removeValue(forKey: action) }
}

enum HotKeyFakes {
    /// `cmdKey | optionKey`
    static let commandOption = UInt32(0x100 | 0x800)
}
