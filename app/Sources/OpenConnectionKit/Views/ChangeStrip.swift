import AppKit
import SwiftUI

/// The strip at the bottom of a window that says what was just done, with the way back beside it. It leaves by itself; Command-Z works longer.
private struct ChangeStrip: ViewModifier {
    @Environment(ChangeHistory.self) private var history

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let said = history.said {
                    HStack(spacing: 10) {
                        Text(verbatim: said.text).lineLimit(2).contentTransition(.opacity)
                        if said.offersUndo {
                            Button("Undo") { history.undo() }.buttonStyle(.link).help("Command-Z does the same")
                        }
                        Button {
                            history.hush()
                        } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.quiet).frame(width: 20, height: 20).contentShape(
                                Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Close").help("Close")
                    }
                    .font(.callout.weight(.medium)).padding(.leading, Theme.Spacing.pt14).padding(.trailing, Theme.Spacing.pt8)
                    .padding(.vertical, Theme.Spacing.pt7).glassPanel(cornerRadius: Theme.Radius.pt14)
                    .background { PointerReader(history: history) }
                    .padding(Theme.Spacing.pt14).transition(.panel(from: .bottom))
                    .accessibilityElement(children: .contain)
                }
            }
            .motion(.lively, value: history.said)
    }
}

extension View {
    /// Shows the strip that says what was just done.
    func changeStrip() -> some View { modifier(ChangeStrip()) }
}

/// Lies behind a strip and answers whether the pointer is on it.
private struct PointerReader: NSViewRepresentable {
    let history: ChangeHistory
    func makeNSView(context: Context) -> PointerView { PointerView(history: history) }
    func updateNSView(_ view: PointerView, context: Context) {}
}

private final class PointerView: NSView {
    private let history: ChangeHistory

    init(history: ChangeHistory) {
        self.history = history
        super.init(frame: .zero)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        history.watch(ObjectIdentifier(self), isUnderPointer: window == nil ? nil : { [weak self] in self?.isUnderPointer ?? false })
    }
    private var isUnderPointer: Bool {
        let pointer = NSEvent.mouseLocation
        // A strip behind another window is not under the pointer.
        guard let window, NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        return bounds.contains(convert(window.convertPoint(fromScreen: pointer), from: nil))
    }
}
