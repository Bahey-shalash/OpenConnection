import AppKit
import SwiftUI

/// Whether a page is there, and whether anybody can see it: starts something once both hold and stops it when one ends.
@MainActor final class Sight {
    private(set) var isRunning = false
    private var isThere = false
    /// Seen until macOS says otherwise: a window that is only just opening has not been told yet.
    private var isSeen = true
    var start: () -> Void = {}
    var stop: () -> Void = {}

    func appeared() { change { isThere = true } }
    func disappeared() { change { isThere = false } }
    func windowIsSeen(_ seen: Bool) { change { isSeen = seen } }
    private func change(_ work: () -> Void) {
        work()
        guard isRunning != (isThere && isSeen) else { return }
        isRunning.toggle()
        if isRunning { start() } else { stop() }
    }
}

private struct WhileSeen: ViewModifier {
    let start: () -> Void
    let stop: () -> Void
    @State private var sight = Sight()
    func body(content: Content) -> some View {
        content
            .background { WindowSightReader { [sight] in sight.windowIsSeen($0) } }
            .onAppear {
                sight.start = start
                sight.stop = stop
                sight.appeared()
            }
            .onDisappear { sight.disappeared() }
    }
}

extension View {
    /// Runs `start` when the page is there to be seen, and `stop` when it leaves or its window is hidden, minimised or covered whole. For what
    /// keeps live numbers coming, which nobody needs behind another window.
    func whileSeen(_ start: @escaping () -> Void, stop: @escaping () -> Void) -> some View { modifier(WhileSeen(start: start, stop: stop)) }
}

/// Says when the window it is in comes into view or is no longer seen at all.
struct WindowSightReader: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> WindowSightView { WindowSightView() }
    func updateNSView(_ view: WindowSightView, context: Context) { view.onChange = onChange }
}

final class WindowSightView: NSView {
    var onChange: (Bool) -> Void = { _ in }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        guard let newWindow else { return }
        center.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: newWindow)
    }
    @objc private func occlusionChanged(_ notification: Notification) {
        guard let window else { return }
        onChange(window.occlusionState.contains(.visible))
    }
}
