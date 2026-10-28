import AppKit
import SwiftUI

/// Keeps the window it is attached to (as a background) above other windows while `floating` is true.
struct WindowLevelSetter: NSViewRepresentable {
    var floating: Bool

    /// The window level for the "Keep the monitor above other windows" setting.
    static func level(floating: Bool) -> NSWindow.Level { floating ? .floating : .normal }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.setAccessibilityElement(false)
        return v
    }
    func updateNSView(_ view: NSView, context: Context) {
        let level = Self.level(floating: floating)
        // The view has no window until SwiftUI has placed it, so the level is set on the next turn.
        DispatchQueue.main.async { [weak view] in view?.window?.level = level }
    }
}
