import Carbon.HIToolbox
import Testing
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
    /// A keyboard layout of macOS by its name, whatever this Mac uses.
    @MainActor static func layout(_ name: String) throws -> TISInputSource {
        let wanted = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name] as CFDictionary
        let found = TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource]
        return try #require(found?.first)
    }
    @MainActor static func keyboard(_ name: String = "US") throws -> KeyboardLayout { KeyboardLayout(source: try layout(name)) }
}
