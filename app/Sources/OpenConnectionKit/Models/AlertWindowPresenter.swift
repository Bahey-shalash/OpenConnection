import AppKit
import Foundation
import Observation

/// Where the alert window opens: near the top of the screen in the middle, and never under the notifications of macOS, which come down in the
/// top right corner. There, two banners once covered the app's name and the address.
enum AlertWindowPlacement {
    /// The width macOS uses for a banner, with its margins.
    static let bannerWidth: CGFloat = 376
    static let topMargin: CGFloat = 40, sideMargin: CGFloat = 12
    /// The width of every question.
    static let questionWidth: CGFloat = 480

    /// The top left corner, in screen coordinates where y grows upwards, of a window `width` wide. `area` is the screen without menu bar and Dock.
    /// A window that has just been made still has a width of its own, and keeps its middle as it takes the width of the question. So it is the
    /// question that is put in its place, whatever the window measures.
    static func topLeft(ofWidth width: CGFloat, on area: CGRect) -> CGPoint {
        let clearOfBanners = area.maxX - bannerWidth - questionWidth
        // On a screen too narrow for both, the question keeps to the left edge.
        let question = max(min(area.midX - questionWidth / 2, clearOfBanners), area.minX + sideMargin)
        return CGPoint(x: question + (questionWidth - width) / 2, y: area.maxY - topMargin)
    }
}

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

    /// Unhides and activates the app, then puts the alert window in its place and in front once SwiftUI has created it.
    public static func showAlertWindow() {
        guard let app = NSApp else { return }
        app.unhide(nil)
        app.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            for window in app.windows where window.identifier?.rawValue.hasPrefix(windowID) == true {
                // The screen the person is looking at.
                let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                if let screen { window.setFrameTopLeftPoint(AlertWindowPlacement.topLeft(ofWidth: window.frame.width, on: screen.visibleFrame)) }
                window.orderFrontRegardless()
            }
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
