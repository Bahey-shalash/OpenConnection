import AppKit
import Clocks
import SwiftUI

/// The window under the menu bar item, for the panel or the callout. It comes without bringing the app to the front, so whatever the person was
/// doing stays where it is.
@MainActor final class MenuBarWindow {
    enum Kind {
        /// Has the keyboard, and closes when the person turns to something else.
        case panel
        /// Says something in passing. It takes no keys from the app in front and leaves by itself.
        case callout
    }
    private final class Panel: NSPanel {
        var takesKeys = false
        override var canBecomeKey: Bool { takesKeys }
        var onCancel: () -> Void = {}
        override func cancelOperation(_ sender: Any?) { onCancel() }
        /// Escape, when nothing in the panel wanted it.
        override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onCancel() } else { super.keyDown(with: event) } }
    }
    private let onClose: () -> Void
    private var shown: (kind: Kind, panel: Panel)?
    private var watchers: [Any] = []
    /// When a panel last closed, in the time of the events.
    private var closedAt: TimeInterval = -1

    init(onClose: @escaping () -> Void) { self.onClose = onClose }

    func isShowing(_ kind: Kind) -> Bool { shown?.kind == kind }

    /// A press on the item closes the open panel. The panel may already have closed because of the same press, which took the keyboard from it.
    func closesForPress(at time: TimeInterval) -> Bool {
        if isShowing(.panel) {
            close()
            return true
        }
        return abs(time - closedAt) < 0.2
    }

    func show(_ kind: Kind, _ content: NSView, under button: NSView?) {
        close()
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.takesKeys = kind == .panel
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.onCancel = { [weak self] in self?.close() }
        panel.setAccessibilityTitle("OpenConnection")
        let anchor = button?.window?.frame ?? .zero
        let screen = button?.window?.screen ?? NSScreen.main
        panel.setFrame(Self.frame(for: content.fittingSize, under: anchor, on: screen?.visibleFrame ?? .zero), display: false)
        panel.contentView = Self.ground(Self.hanging(content))
        shown = (kind, panel)
        if kind == .panel {
            panel.makeKeyAndOrderFront(nil)
            // Inside the glass nothing would have the keyboard, and the arrow keys would do nothing.
            panel.makeFirstResponder(content)
            watch(panel)
        } else {
            Motion.fadeIn(panel)
        }
    }
    /// `atOnce` when what it says is changing with the same click: it would be read as it goes.
    func close(atOnce: Bool = false) {
        guard let shown else { return }
        self.shown = nil
        if shown.kind == .panel { closedAt = SystemClock().uptime() }
        for watcher in watchers { NSEvent.removeMonitor(watcher) }
        watchers = []
        NotificationCenter.default.removeObserver(self)
        // Its views, and what they follow, go now and not with the next panel.
        if atOnce {
            shown.panel.orderOut(nil)
            shown.panel.contentView = nil
        } else {
            Motion.fadeOut(shown.panel) { shown.panel.contentView = nil }
        }
        onClose()
    }

    /// Under the left edge of the item, as far as the screen has room.
    static func frame(for size: CGSize, under item: CGRect, on area: CGRect) -> CGRect {
        let margin: CGFloat = 8
        let x = max(area.minX + margin, min(item.minX, area.maxX - size.width - margin))
        return CGRect(x: x, y: min(item.minY, area.maxY) - size.height - 4, width: size.width, height: size.height)
    }

    /// Closes the panel when the person clicks elsewhere or another window takes the keyboard. A sheet or a menu of the panel's own does not count.
    private func watch(_ panel: Panel) {
        if let outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.close() }) {
            watchers.append(outside)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(lostKeyboard), name: NSWindow.didResignKeyNotification, object: panel)
    }
    @objc private func lostKeyboard() { if shown?.panel.attachedSheet == nil { close() } }

    /// Hangs `content` from the top edge. When it needs more room than the window has yet, its end is cut off for a moment, and not its top.
    static func hanging(_ content: NSView) -> NSView {
        let holder = NSView()
        holder.clipsToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(content)
        // Weaker than the window's wish to keep its size, which `WindowFit` changes.
        let bottom = content.bottomAnchor.constraint(equalTo: holder.bottomAnchor)
        bottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: holder.topAnchor), content.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: holder.trailingAnchor), bottom
        ])
        return holder
    }

    /// The material of the menus of the menu bar, with round corners.
    private static func ground(_ content: NSView) -> NSView {
        let corner = Theme.Radius.pt14
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = corner
            glass.contentView = content
            // The glass throws a faint shadow into the square corners of the window, and in the dark macOS drew its outline around that.
            let round = NSView()
            round.wantsLayer = true
            round.layer?.cornerRadius = corner
            round.layer?.masksToBounds = true
            glass.frame = round.bounds
            glass.autoresizingMask = [.width, .height]
            round.addSubview(glass)
            return round
        }
        let ground = NSVisualEffectView()
        ground.material = .popover
        ground.state = .active
        ground.maskImage = mask(corner: corner)
        content.frame = ground.bounds
        content.autoresizingMask = [.width, .height]
        ground.addSubview(content)
        return ground
    }
    private static func mask(corner: CGFloat) -> NSImage {
        let side = corner * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: corner, left: corner, bottom: corner, right: corner)
        image.resizingMode = .stretch
        return image
    }
}

/// Views whose buttons work on the first click, also in a window without the keyboard.
final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension View {
    /// The ground under the text on the glass. On clear glass the wallpaper shone through small gray text (see `glassPanel`).
    func menuBarGround() -> some View { background(Color(nsColor: .windowBackgroundColor).opacity(0.8)) }
}
