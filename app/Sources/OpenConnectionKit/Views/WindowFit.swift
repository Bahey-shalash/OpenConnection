import AppKit
import SwiftUI

extension View {
    /// The content of a window that is as large as its content. macOS follows only changes that are not animated: after an animated one the window
    /// kept its size, and the opened part of a question was cut off above and below. Goes with `windowResizability(.contentMinSize)`.
    func sizesItsWindow() -> some View { modifier(WindowFit()) }
}

/// Where a window goes when its content is another size.
enum WindowFitting {
    /// The top edge and the middle stay where they are. A window that would reach below the screen moves up, as far as there is room.
    static func frame(_ frame: CGRect, for content: CGSize, bars: CGFloat, on area: CGRect?) -> CGRect {
        let size = CGSize(width: content.width, height: content.height + bars)
        var origin = CGPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height)
        if let area { origin.y = min(max(origin.y, area.minY), max(area.maxY - size.height, area.minY)) }
        return CGRect(origin: origin, size: size)
    }
    /// Whether something of the new content would be cut off as long as the window has its old size.
    static func needsRoom(_ frame: CGRect, for target: CGRect) -> Bool { target.width > frame.width || target.height > frame.height }
}

private struct WindowFit: ViewModifier {
    @State private var place = WindowPlace()
    func body(content: Content) -> some View {
        content.fixedSize()
            .onGeometryChange(for: CGSize.self, of: \.size) { place.fit($0) }
            // The content hangs from the top while the window catches up.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(WindowFinder(place: place).accessibilityHidden(true))
    }
}

@MainActor private final class WindowPlace {
    weak var window: NSWindow? {
        didSet {
            if window !== oldValue {
                fits = false
                if let size { fit(size) }
            }
        }
    }
    private var size: CGSize?
    private var fits = false
    func fit(_ size: CGSize) {
        self.size = size
        guard let window, size.width > 0, size.height > 0 else { return }
        window.styleMask.remove(.resizable)
        let target = WindowFitting.frame(
            window.frame, for: size, bars: window.frame.height - window.contentLayoutRect.height, on: window.screen?.visibleFrame)
        defer { fits = true }
        guard target != window.frame else { return }
        // A window that has just come is put in its place by others: a movement that is still going on would take it from there.
        if fits { Motion.move(window, to: target) } else { window.setFrame(target, display: true) }
    }
}

private struct WindowFinder: NSViewRepresentable {
    let place: WindowPlace
    func makeNSView(context: Context) -> Finder { Finder(place: place) }
    func updateNSView(_ view: Finder, context: Context) {}
    final class Finder: NSView {
        private let place: WindowPlace
        init(place: WindowPlace) {
            self.place = place
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place.window = window
        }
    }
}
