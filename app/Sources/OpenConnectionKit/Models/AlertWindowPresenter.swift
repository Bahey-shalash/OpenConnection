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
    /// What the window should show, whether as the small badge, and how many questions have come so far.
    struct News: Equatable {
        var kind: AlertKind?
        var arrivals = 0
        var isMinimized = false
    }
    private let news: @MainActor () -> News
    private var open: ((String) -> Void)?
    private var dismiss: ((String) -> Void)?
    private let isOpen: @MainActor () -> Bool
    private let bringForward: @MainActor () -> Void
    private let willOpen: @MainActor () -> Void
    private let farewell: @MainActor () async -> Void
    private let keepInSight: @MainActor (Bool) -> Void
    private var last = News()
    private var closes = 0
    private var observing = false
    /// The app the question came in front of. It gets the keyboard back after the last answer.
    private var interrupted: NSRunningApplication?

    /// `kind` is what the alert window should show now, `AlertCoordinator.nextKind` in the app, and `arrivals` counts the questions: for a new
    /// one a window that the person closed (`isOpen`) opens again. `willOpen` runs before the window opens by itself, `farewell` after the last
    /// question, and the window closes when it returns.
    /// `bringForward` runs after the window was opened. A hidden app (`open -j`, or hidden by the user) otherwise keeps the
    /// alert window hidden, and nobody sees the alert. The default shows the app and puts the alert window in front.
    /// `keepInSight` holds the window over those of other apps, or lets it go again.
    public init(
        kind: @escaping @MainActor () -> AlertKind?, arrivals: @escaping @MainActor () -> Int = { 0 },
        isMinimized: @escaping @MainActor () -> Bool = { false },
        isOpen: @escaping @MainActor () -> Bool = { AlertWindowPresenter.isOnScreen }, willOpen: @escaping @MainActor () -> Void = {},
        farewell: @escaping @MainActor () async -> Void = {}, bringForward: @escaping @MainActor () -> Void = AlertWindowPresenter.showAlertWindow,
        keepInSight: @escaping @MainActor (Bool) -> Void = AlertWindowPresenter.keepAlertWindowInSight
    ) {
        news = { News(kind: kind(), arrivals: arrivals(), isMinimized: isMinimized()) }
        self.keepInSight = keepInSight
        self.isOpen = isOpen
        self.willOpen = willOpen
        self.farewell = farewell
        self.bringForward = bringForward
    }

    public static var isOnScreen: Bool { window != nil }
    /// Holds the alert window over those of other apps, or lets it go again.
    public static func keepAlertWindowInSight(_ on: Bool) { window?.level = on ? .floating : .normal }
    /// The alert window while it is on screen.
    private static var window: NSWindow? { NSApp?.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true && $0.isVisible } }

    /// Puts the alert window in its place and in front once SwiftUI has created it. The app does not come forward with it: the keyboard stays
    /// where the person is typing. Someone who works with VoiceOver would not notice such a window, so it takes them there.
    public static func showAlertWindow() {
        guard let app = NSApp else { return }
        let typingIn = app.keyWindow
        if NSWorkspace.shared.isVoiceOverEnabled {
            app.unhide(nil)
            app.activate(ignoringOtherApps: true)
        } else if app.isHidden {
            app.unhideWithoutActivation()
        }
        DispatchQueue.main.async {
            guard let window = app.windows.first(where: { $0.identifier?.rawValue.hasPrefix(windowID) == true }) else { return }
            // The screen the person is looking at.
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let screen { window.setFrameTopLeftPoint(AlertWindowPlacement.topLeft(ofWidth: window.frame.width, on: screen.visibleFrame)) }
            window.orderFrontRegardless()
            // The same for someone who types in another window of this app.
            if let typingIn, typingIn !== window, typingIn.isVisible, window.isKeyWindow, !NSWorkspace.shared.isVoiceOverEnabled { typingIn.makeKey() }
        }
    }

    private func openAlertWindow() {
        willOpen()
        let front = NSWorkspace.shared.frontmostApplication
        interrupted = front == .current ? nil : front
        open?(Self.windowID)
        bringForward()
    }
    /// A click on Allow made this the app in front. With the question gone the person is back where they were, also when the main window is open
    /// somewhere behind, unless they have gone there meanwhile.
    private func giveBackKeyboard() {
        guard let interrupted, let app = NSApp, app.isActive, app.keyWindow == nil || app.keyWindow === Self.window else { return }
        app.yieldActivation(to: interrupted)
        interrupted.activate()
    }

    public var isAttached: Bool { open != nil }

    /// Gives the presenter the host's window actions. The first call also opens the window for an alert that is already
    /// waiting. Later calls only replace the actions, so a window that attaches again does not reopen a closed alert window.
    public func attach(open: @escaping (String) -> Void, dismiss: @escaping (String) -> Void) {
        let first = self.open == nil
        self.open = open
        self.dismiss = dismiss
        if first, news().kind != nil { openAlertWindow() }
        observe()
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        last = withObservationTracking {
            news()
        } onChange: { [weak self] in
            Task { @MainActor in self?.newsChanged() }
        }
    }

    private func newsChanged() {
        observing = false
        let old = last
        observe()
        if last.kind == nil {
            if old.kind != nil { close() }
        } else if old.kind == nil || last.arrivals > old.arrivals && !isOpen() {
            openAlertWindow()
        } else if last.isMinimized != old.isMinimized {
            // The badge says that something waits, so it must not end up behind the app that gets the keyboard back.
            keepInSight(last.isMinimized)
            if last.isMinimized { giveBackKeyboard() }
        }
    }
    private func close() {
        // The line about the answer stays readable over the app that gets the keyboard back.
        keepInSight(true)
        giveBackKeyboard()
        closes += 1
        let mine = closes
        Task {
            await farewell()
            // A later answer has a farewell of its own, which ends the window.
            guard mine == closes else { return }
            // Another question may have come meanwhile, and shows in the same window: shrunk to its badge it stays over the others.
            let now = news()
            keepInSight(now.kind != nil && now.isMinimized)
            guard now.kind == nil else { return }
            // The person may have clicked "Change" on the answer.
            giveBackKeyboard()
            interrupted = nil
            dismiss?(Self.windowID)
        }
    }
}
