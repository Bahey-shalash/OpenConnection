import AppKit
import Foundation
import Observation

/// Opens the alert window when an alert starts waiting and closes it when none is left (U15). It lives with the model, not
/// in a view, so it works with the menu bar item hidden and the main window closed (BUG-ACT-01, BUG-MDL-11). The host hands
/// it the window actions at launch.
@MainActor public final class AlertWindowPresenter {
    public static let windowID = AppWindow.alert.id
    private let kind: @MainActor () -> AlertKind?
    private var open: ((String) -> Void)?
    private var dismiss: ((String) -> Void)?
    private let bringForward: @MainActor () -> Void
    private var last: AlertKind?
    private var observing = false

    /// `kind` is what the alert window should show now, `AlertCoordinator.nextKind` in the app.
    /// `bringForward` runs after the window was opened. A hidden app (`open -j`, or hidden by the user) otherwise keeps the
    /// alert window hidden, and nobody sees the alert. The default shows the app and puts the alert window in front.
    public init(kind: @escaping @MainActor () -> AlertKind?, bringForward: @escaping @MainActor () -> Void = AlertWindowPresenter.showAlertWindow) {
        self.kind = kind
        self.bringForward = bringForward
    }

    /// Unhides and activates the app, then orders the alert window to the front once SwiftUI has created it.
    public static func showAlertWindow() {
        guard let app = NSApp else { return }
        app.unhide(nil)
        app.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            for window in app.windows where window.identifier?.rawValue.hasPrefix(windowID) == true { window.orderFrontRegardless() }
        }
    }

    private func openAlertWindow() {
        open?(Self.windowID)
        bringForward()
    }

    public var isAttached: Bool { open != nil }

    /// Gives the presenter the host's window actions. The first call also opens the window for an alert that is already
    /// waiting. Later calls only replace the actions, so a window that attaches again does not reopen a closed alert window.
    public func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        let first = self.open == nil
        self.open = open
        self.dismiss = dismiss
        if first, kind() != nil { openAlertWindow() }
        observe()
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        last = withObservationTracking {
            kind()
        } onChange: { [weak self] in
            Task { @MainActor in self?.kindChanged() }
        }
    }

    private func kindChanged() {
        observing = false
        let old = last
        observe()
        if last != nil, old == nil { openAlertWindow() } else if last == nil, old != nil { dismiss?(Self.windowID) }
    }
}
