import Foundation
import Carbon.HIToolbox
import AppKit

/// A global shortcut: a key code and Carbon modifier flags (`cmdKey`, `optionKey`, `controlKey`, `shiftKey`).
public struct HotKeyCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }
    /// The keys that are called the same on every keyboard, and what the others carry on an American one, for a layout macOS says nothing about.
    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I",
        35: "P",
        37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 49: "Space", 36: "Return", 48: "Tab", 51: "Delete",
        53: "Esc",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑"
    ]
    /// What stands on the key of the keyboard in use: a shortcut is kept by the place of its key.
    @MainActor func keyName(on keyboard: KeyboardLayout) -> String {
        keyboard.character(on: keyCode, withCommand: modifiers & UInt32(cmdKey) != 0) ?? Self.keyNames[keyCode].map(tr) ?? tr("Key %lld", Int(keyCode))
    }
    /// Like ⌃⌥⌘M, in the order the system shows modifiers.
    @MainActor func display(on keyboard: KeyboardLayout) -> String {
        (modifiers & UInt32(controlKey) != 0 ? "⌃" : "") + (modifiers & UInt32(optionKey) != 0 ? "⌥" : "")
            + (modifiers & UInt32(shiftKey) != 0 ? "⇧" : "") + (modifiers & UInt32(cmdKey) != 0 ? "⌘" : "") + keyName(on: keyboard)
    }
}

/// The keyboard layout in use. The person can change it at any time, and then the same key carries another letter.
@MainActor @Observable public final class KeyboardLayout {
    static let inUse = KeyboardLayout(source: current(), follows: true)
    private var source: TISInputSource?
    /// Another layout is in use now.
    @ObservationIgnored var onChange: (() -> Void)?

    /// One that writes no Latin letters gives way to the one macOS takes for shortcuts then.
    private static func current() -> TISInputSource? { TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() }
    init(source: TISInputSource?, follows: Bool = false) {
        self.source = source
        guard follows else { return }
        let changed = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        DistributedNotificationCenter.default().addObserver(forName: changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.use(Self.current()) }
        }
    }
    func use(_ source: TISInputSource?) {
        self.source = source
        onChange?()
    }
    /// The character the key writes, as a capital, or nil for one that writes none. Some keyboards carry other letters while Command is held.
    func character(on keyCode: UInt32, withCommand: Bool) -> String? {
        guard Self.writes(keyCode), let source, let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var written = [UniChar](repeating: 0, count: 4)
        var count = 0
        var deadKeys: UInt32 = 0
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(
                bytes.assumingMemoryBound(to: UCKeyboardLayout.self).baseAddress, UInt16(keyCode), UInt16(kUCKeyActionDisplay),
                withCommand ? UInt32(cmdKey >> 8) : 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, written.count, &count, &written)
        }
        let text = String(decoding: written.prefix(count), as: UTF16.self)
        guard status == noErr, text.contains(where: { !$0.isWhitespace && $0.unicodeScalars.allSatisfy { $0.value >= 32 } }) else { return nil }
        let capital = text.uppercased()
        return capital.count == text.count ? capital : text
    }
    /// The keys for letters, digits and signs. Those of the number pad write the same signs and are told apart by their number.
    private static func writes(_ keyCode: UInt32) -> Bool { keyCode <= 50 && ![36, 48, 49].contains(Int(keyCode)) }
}

public enum HotKeyAction: String, CaseIterable, Identifiable, Sendable {
    case controlCenter, monitor
    public var id: String { rawValue }
    public var title: String { self == .controlCenter ? tr("Show the menu bar panel") : tr("Show the map") }
}

public enum HotKeyValidation: Error, Equatable, CustomStringConvertible, Sendable {
    case needsModifier, reserved(String), duplicate(HotKeyAction), unavailable
    public var description: String {
        switch self {
        case .needsModifier: tr("Use at least one of Control, Option or Command, so the shortcut does not fire while typing.")
        case .reserved(let name): tr("%@ is a system shortcut. Choose another.", name)
        case .duplicate(let a): tr("That combination is already used for “%@”.", a.title)
        case .unavailable: tr("Another app already holds that combination.")
        }
    }
    /// With Command alone, by what stands on the key, and by their place for the two that write nothing.
    private static let reservedSigns: Set<String> = ["Q", "H", "W", "M", ","], reservedKeys: [UInt32: String] = [49: "⌘Space", 48: "⌘Tab"]
    /// Checks a combination before it is registered.
    @MainActor static func check(
        _ combo: HotKeyCombo, action: HotKeyAction, existing: [HotKeyAction: HotKeyCombo], on keyboard: KeyboardLayout
    ) -> HotKeyValidation? {
        if combo.modifiers & UInt32(cmdKey | controlKey | optionKey) == 0 { return .needsModifier }
        if combo.modifiers == UInt32(cmdKey) {
            if let name = reservedKeys[combo.keyCode] { return .reserved(name) }
            if reservedSigns.contains(combo.keyName(on: keyboard)) { return .reserved(combo.display(on: keyboard)) }
        }
        if let other = existing.first(where: { $0.key != action && $0.value == combo })?.key { return .duplicate(other) }
        return nil
    }
}

/// What a key pressed while a shortcut is being recorded means.
public enum HotKeyPress: Equatable, Sendable {
    case cancel, clear
    case take(HotKeyCombo)
    /// It cannot be used; recording goes on and the reason stands beside the field.
    case refuse(HotKeyValidation)

    @MainActor init(keyCode: UInt32, modifiers: UInt32, action: HotKeyAction, existing: [HotKeyAction: HotKeyCombo], on keyboard: KeyboardLayout) {
        switch (keyCode, modifiers) {
        case (53, 0): self = .cancel  // Escape
        case (51, 0), (117, 0): self = .clear  // Delete
        default:
            let combo = HotKeyCombo(keyCode: keyCode, modifiers: modifiers)
            let problem = HotKeyValidation.check(combo, action: action, existing: existing, on: keyboard)
            self = problem.map { .refuse($0) } ?? .take(combo)
        }
    }
}

/// Registers system-wide shortcuts. The real one uses Carbon's hot key API, which needs no special permission.
@MainActor public protocol HotKeyRegistering: AnyObject {
    /// Returns false when the system refuses the combination (another app holds it).
    func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool
    func unregister(_ action: HotKeyAction)
    var onTrigger: ((HotKeyAction) -> Void)? { get set }
}

@MainActor public final class CarbonHotKeys: HotKeyRegistering {
    public var onTrigger: ((HotKeyAction) -> Void)?
    private var refs: [HotKeyAction: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4F434B59  // 'OCKY'
    public init() {}
    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let box = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                var id = EventHotKeyID()
                GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard let userData, id.signature == CarbonHotKeys.signature,
                    let action = HotKeyAction.allCases.indices.contains(Int(id.id)) ? HotKeyAction.allCases[Int(id.id)] : nil
                else { return noErr }
                let me = Unmanaged<CarbonHotKeys>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { MainActor.assumeIsolated { me.onTrigger?(action) } }
                return noErr
            }, 1, &spec, box, &handler)
    }
    public func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool {
        installHandlerIfNeeded()
        unregister(action)
        guard let index = HotKeyAction.allCases.firstIndex(of: action) else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.modifiers, EventHotKeyID(signature: Self.signature, id: UInt32(index)), GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[action] = ref
        return true
    }
    public func unregister(_ action: HotKeyAction) { if let r = refs.removeValue(forKey: action) { UnregisterEventHotKey(r) } }
}

/// Keeps registrations in step with the saved shortcuts and reports problems per action.
@MainActor @Observable public final class HotKeyCoordinator {
    /// The shortcut being recorded, so that only one row listens at a time. Meanwhile no shortcut works: the keys belong to the recording, and one
    /// that is in use would open its window instead.
    public var recording: HotKeyAction? {
        didSet {
            if recording == nil {
                if oldValue != nil, let saved { apply(saved) }
            } else {
                HotKeyAction.allCases.forEach(registrar.unregister)
            }
        }
    }
    /// The shortcuts that were asked for last.
    @ObservationIgnored private var saved: AppSettings.HotKeys?
    /// Not tracked: the shortcut rows read it when the stored shortcut changes.
    @ObservationIgnored public private(set) var errors: [HotKeyAction: HotKeyValidation] = [:]
    @ObservationIgnored private let registrar: any HotKeyRegistering
    @ObservationIgnored public var perform: ((HotKeyAction) -> Void)? { didSet { registrar.onTrigger = perform } }
    let keyboard: KeyboardLayout
    init(registrar: any HotKeyRegistering, keyboard: KeyboardLayout = .inUse) {
        self.registrar = registrar
        self.keyboard = keyboard
        // The same key can be one of the system's shortcuts on another keyboard.
        keyboard.onChange = { [weak self] in if let self, let saved { apply(saved) } }
    }

    public func apply(_ settings: AppSettings.HotKeys) {
        saved = settings
        guard recording == nil else { return }
        errors = [:]
        let wanted: [HotKeyAction: HotKeyCombo] = [.controlCenter: settings.controlCenter, .monitor: settings.monitor].compactMapValues { $0 }
        for action in HotKeyAction.allCases {
            guard let combo = wanted[action] else {
                registrar.unregister(action)
                continue
            }
            if let problem = HotKeyValidation.check(combo, action: action, existing: wanted, on: keyboard) {
                errors[action] = problem
                registrar.unregister(action)
                continue
            }
            if !registrar.register(action, combo: combo) { errors[action] = .unavailable }
        }
    }
}
