import AppKit
import SwiftUI

/// Which key events of the connection alert are a key being held, not an answer. SwiftUI's keyboard shortcuts cannot tell a repeat from a press, so a
/// Return or Escape held since before the alert showed would answer it, and every alert after it, as soon as the first second had passed.
enum AlertHeldKey {
    /// Return, the keypad's Enter and Escape: the keys that answer, with or without a modifier.
    static let answerKeyCodes: Set<UInt16> = [36, 76, 53]
    static func isHeldAnswerKey(keyCode: UInt16, isRepeat: Bool) -> Bool { isRepeat && answerKeyCodes.contains(keyCode) }
}

/// Drops the repeats of a held answer key before they reach the shortcuts of the alert it sits in. Only that window's events are looked at.
struct AlertHeldKeyGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> GuardView { GuardView() }
    func updateNSView(_ view: GuardView, context: Context) {}
    static func dismantleNSView(_ view: GuardView, coordinator: ()) { view.stop() }

    final class GuardView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, AlertHeldKey.isHeldAnswerKey(keyCode: event.keyCode, isRepeat: event.isARepeat) else {
                    return event
                }
                return nil
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// Hears of a press of the mouse anywhere on the view it lies behind, whatever is hit there. The press goes on to its button or text.
struct AlertClickWatch: NSViewRepresentable {
    let pressed: @MainActor () -> Void
    func makeNSView(context: Context) -> WatchView { WatchView() }
    func updateNSView(_ view: WatchView, context: Context) { view.pressed = pressed }
    static func dismantleNSView(_ view: WatchView, coordinator: ()) { view.stop() }

    final class WatchView: NSView {
        var pressed: @MainActor () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                if let self, event.window === self.window, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) { self.pressed() }
                return event
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
