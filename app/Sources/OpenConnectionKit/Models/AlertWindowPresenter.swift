import Foundation
import Observation

/// Opens the alert window when an alert starts waiting and closes it when none is left (U15). It lives with the model, not
/// in a view, so it works with the menu bar item hidden and the main window closed (BUG-ACT-01, BUG-MDL-11). The host hands
/// it the window actions at launch.
@MainActor public final class AlertWindowPresenter {
    public static let windowID = "alert"
    private let kind: @MainActor () -> AlertKind?
    private var open: ((String) -> Void)?
    private var dismiss: ((String) -> Void)?
    private var last: AlertKind?
    private var observing = false

    /// `kind` is what the alert window should show now, `AlertCoordinator.nextKind` in the app.
    public init(kind: @escaping @MainActor () -> AlertKind?) { self.kind = kind }

    public var isAttached: Bool { open != nil }

    /// Gives the presenter the host's window actions. The first call also opens the window for an alert that is already
    /// waiting. Later calls only replace the actions, so a window that attaches again does not reopen a closed alert window.
    public func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        let first = self.open == nil
        self.open = open
        self.dismiss = dismiss
        if first, kind() != nil { open(Self.windowID) }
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
        if last != nil, old == nil { open?(Self.windowID) } else if last == nil, old != nil { dismiss?(Self.windowID) }
    }
}
