import AppKit
import SwiftUI

/// Lies behind a view and answers whether the pointer is on it. macOS does not always say when a pointer leaves, after a menu for example.
struct PointerReader: NSViewRepresentable {
    typealias Answer = @MainActor () -> Bool
    /// Gets the answer when the view comes into a window, and nil when it leaves.
    let report: (ObjectIdentifier, Answer?) -> Void
    func makeNSView(context: Context) -> PointerView { PointerView(report: report) }
    func updateNSView(_ view: PointerView, context: Context) {}
}

final class PointerView: NSView {
    private let report: (ObjectIdentifier, PointerReader.Answer?) -> Void

    init(report: @escaping (ObjectIdentifier, PointerReader.Answer?) -> Void) {
        self.report = report
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        report(ObjectIdentifier(self), window == nil ? nil : { [weak self] in self?.isUnderPointer ?? false })
    }
    private var isUnderPointer: Bool {
        let pointer = NSEvent.mouseLocation
        // A view behind another window is not under the pointer.
        guard let window, NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        return bounds.contains(convert(window.convertPoint(fromScreen: pointer), from: nil))
    }
}

/// Holds what a view reported about the pointer.
@MainActor final class PointerWatch {
    var isUnderPointer: PointerReader.Answer?
}
