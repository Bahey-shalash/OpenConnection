import SwiftUI

/// The strip at the bottom of a window that says what was just done, with the way back beside it. It leaves by itself; Command-Z works longer.
private struct ChangeStrip: ViewModifier {
    @Environment(ChangeHistory.self) private var history

    func body(content: Content) -> some View {
        @Bindable var history = history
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
                            Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 20, height: 20).contentShape(
                                Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Close").help("Close")
                    }
                    .font(.callout.weight(.medium)).padding(.leading, Theme.Spacing.pt14).padding(.trailing, Theme.Spacing.pt8)
                    .padding(.vertical, Theme.Spacing.pt7).glassPanel(cornerRadius: Theme.Radius.pt14)
                    .padding(Theme.Spacing.pt14).transition(.panel(from: .bottom))
                    .accessibilityElement(children: .contain)
                }
            }
            .motion(.lively, value: history.said)
            .onChange(of: history.said) { _, said in
                if let said { AccessibilityNotification.Announcement(said.text).post() }
            }
            .errorAlert($history.problem)
    }
}

extension View {
    /// Shows the strip that says what was just done.
    func changeStrip() -> some View { modifier(ChangeStrip()) }
}
