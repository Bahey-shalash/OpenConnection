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
    }

    private let windows: @MainActor () -> [WindowFacts]
    private let isHidden: @MainActor () -> Bool
    private let show: @MainActor (Bool) -> Void
    /// Told when the first of these windows opened (true) or the last one closed (false).
    public var onChange: @MainActor (Bool) -> Void = { _ in }
    /// Told when any window closed while none of these is open: the panel, a question.
    public var onSmallClose: @MainActor () -> Void = {}
    private var isShown = true
    private var observers: [any NSObjectProtocol] = []

    /// `windows` and `isHidden` report the app's state, `show` puts the app in the Dock (with its menus) or takes it out.
    init(windows: @escaping @MainActor () -> [WindowFacts], isHidden: @escaping @MainActor () -> Bool, show: @escaping @MainActor (Bool) -> Void) {
        self.windows = windows
        self.isHidden = isHidden
        self.show = show
    }

    /// For the running app.
    public convenience init() {
        self.init(
            windows: {
                NSApplication.shared.windows.map {
                    WindowFacts(
                        identifier: $0.identifier?.rawValue, isVisible: $0.isVisible, isMiniaturized: $0.isMiniaturized,
                        isOrdinary: $0.styleMask.contains(.titled) && $0.canBecomeMain)
                }
            }, isHidden: { NSApplication.shared.isHidden },
            show: { shown in
                NSApplication.shared.setActivationPolicy(shown ? .regular : .accessory)
                // The menus of an app that joins the Dock appear once it is activated.
                if shown { NSApplication.shared.activate(ignoringOtherApps: true) }
            })
    }

    /// Follows the windows from now on. `withoutWindow`: the app starts without one, so it leaves the Dock at once. Otherwise its window is
    /// about to open, and the app keeps its place.
    public func start(withoutWindow: Bool) {
        guard observers.isEmpty else { return }
        if withoutWindow { set(false) }
        let changes = [
            NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification
        ]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A closing window is still visible while this is sent, so look a turn later.
                Task { @MainActor in
                    self?.update()
                    if name == NSWindow.willCloseNotification { self?.closed() }
                }
            }
        }
    }

    func update() {
        // A hidden app shows no window and must stay in the Dock, where the person brings it back.
        guard !isHidden() else { return }
        set(windows().contains(where: Self.counts))
    }

    func closed() { if !isShown { onSmallClose() } }

    private static func counts(_ window: WindowFacts) -> Bool {
        let comesByItself = [AppWindow.alert, .controlCenter].contains { window.identifier?.hasPrefix($0.id) == true }
        return window.isOrdinary && !comesByItself && (window.isVisible || window.isMiniaturized)
    }

    private func set(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        show(shown)
        onChange(shown)
    }
}
