import AppKit
import SwiftUI

/// Tells a view whether its window is open, in time for the view to give up what it holds when the window closes.
///
/// SwiftUI keeps the content of a closed `Window` and stops updating it, so a state change made in `onDisappear` only takes effect when
/// the window opens again. This view writes the binding while the window is about to close and lets the window update once more.
struct WindowOpenReader: NSViewRepresentable {
    @Binding var isOpen: Bool

    func makeNSView(context: Context) -> WindowOpenView { WindowOpenView() }
    func updateNSView(_ view: WindowOpenView, context: Context) { view.onChange = { if isOpen != $0 { isOpen = $0 } } }
}

final class WindowOpenView: NSView {
    var onChange: (Bool) -> Void = { _ in }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didChangeOcclusionStateNotification] { center.removeObserver(self, name: name, object: window) }
        guard let newWindow else { return }
        center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: newWindow)
        center.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
    }
    @objc private func windowWillClose(_ notification: Notification) {
        onChange(false)
        // The last update this content gets: without it the views it no longer wants would live on in the closed window.
        window?.layoutIfNeeded()
    }
    /// A window that shows again after closing says so only here. A window merely covered by others keeps its content.
    @objc private func occlusionChanged(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { onChange(true) }
    }
}
