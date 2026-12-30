import AppKit

/// Shows the app in the Dock only while one of its windows is open. It runs all day for its menu bar item and its questions, and an icon for
/// that would only be in the way. A question and the menu bar panel do not count as windows: they come and go by themselves.
@MainActor public final class DockPresence {
    /// What the decision needs to know about one window.
    struct WindowFacts: Equatable {
        /// The scene's identifier, which SwiftUI puts at the start of the window's.
        var identifier: String?
        var isVisible: Bool
        var isMiniaturized: Bool
        /// A window with a title bar that can be the main one, unlike the menu bar item's or a tooltip's.
        var isOrdinary: Bool
        /// It gets what is typed.
        var isKey = false
    }

    private let windows: @MainActor () -> [WindowFacts]
    private let isHidden: @MainActor () -> Bool
    private let show: @MainActor (Bool) -> Void
    private let isActive: @MainActor () -> Bool
    private let focus: @MainActor () -> Void
    /// Told when the first of these windows opened (true) or the last one closed (false).
    public var onChange: @MainActor (Bool) -> Void = { _ in }
    private var isShown = true
    /// The app has just joined the Dock and none of its windows got the keyboard yet.
    private var awaitsKeyboard = false
    private var observers: [any NSObjectProtocol] = []

    /// `windows`, `isHidden` and `isActive` report the app's state, `show` puts the app in the Dock (with its menus) or takes it out, and
    /// `focus` gives the front window the keyboard.
    init(
        windows: @escaping @MainActor () -> [WindowFacts], isHidden: @escaping @MainActor () -> Bool, show: @escaping @MainActor (Bool) -> Void,
        isActive: @escaping @MainActor () -> Bool = { true }, focus: @escaping @MainActor () -> Void = {}
    ) {
        self.windows = windows
        self.isHidden = isHidden
        self.show = show
        self.isActive = isActive
        self.focus = focus
    }

    /// For the running app.
    public convenience init() {
        self.init(
            windows: { NSApplication.shared.windows.map(Self.facts) }, isHidden: { NSApplication.shared.isHidden },
            show: { shown in
                NSApplication.shared.setActivationPolicy(shown ? .regular : .accessory)
                // The menus of an app that joins the Dock appear once it is activated.
                if shown { NSApplication.shared.activate(ignoringOtherApps: true) }
            }, isActive: { NSApplication.shared.isActive },
            focus: { NSApplication.shared.orderedWindows.first { Self.counts(Self.facts($0)) && $0.isVisible }?.makeKey() })
    }
    private static func facts(_ window: NSWindow) -> WindowFacts {
        WindowFacts(
            identifier: window.identifier?.rawValue, isVisible: window.isVisible, isMiniaturized: window.isMiniaturized,
            isOrdinary: window.styleMask.contains(.titled) && window.canBecomeMain, isKey: window.isKeyWindow)
    }

    /// Follows the windows from now on. `withoutWindow`: the app starts without one, so it leaves the Dock at once. Otherwise its window is
    /// about to open, and the app keeps its place.
    public func start(withoutWindow: Bool) {
        guard observers.isEmpty else { return }
        if withoutWindow { set(false) }
        let changes = [
            NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification, NSWindow.didResignKeyNotification, NSApplication.didBecomeActiveNotification
        ]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A closing window is still visible while this is sent, so look a turn later.
                Task { @MainActor in self?.update() }
            }
        }
    }

    func update() {
        // A hidden app shows no window and must stay in the Dock, where the person brings it back.
        guard !isHidden() else { return }
        let windows = windows()
        set(windows.contains(where: Self.counts))
        handKeyboardOver(to: windows)
    }

    /// macOS gives the keyboard back to the window that had it before the app came forward. For a window opened from the menu bar panel that
    /// is the panel, which is gone by then, and the new window would need a click before it takes what is typed.
    private func handKeyboardOver(to windows: [WindowFacts]) {
        guard awaitsKeyboard else { return }
        if windows.contains(where: { Self.counts($0) && $0.isKey }) {
            awaitsKeyboard = false
        } else if isActive(), !windows.contains(where: \.isKey) {
            focus()
        }
    }

    private static func counts(_ window: WindowFacts) -> Bool {
        let comesByItself = [AppWindow.alert, .controlCenter].contains { window.identifier?.hasPrefix($0.id) == true }
        return window.isOrdinary && !comesByItself && (window.isVisible || window.isMiniaturized)
    }

    private func set(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        awaitsKeyboard = shown
        show(shown)
        onChange(shown)
    }
}
