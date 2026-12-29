import SwiftUI

/// How things answer the pointer: a row that can be clicked lights up under it, gives way while it is pressed and springs back.

/// A fold whose whole row opens it, the words as well as the arrow.
struct WholeRowDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            Motion.run(.standard) { configuration.isExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0)).frame(width: 12).accessibilityHidden(true)
                configuration.label
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableRow()).accessibilityValue(Text(configuration.isExpanded ? "Open" : "Closed"))
        if configuration.isExpanded { configuration.content.transition(.card) }
    }
}
extension DisclosureGroupStyle where Self == WholeRowDisclosure {
    static var wholeRow: WholeRowDisclosure { WholeRowDisclosure() }
}

/// A row, a card or a tile that is one button.
struct PressableRow: ButtonStyle {
    var cornerRadius: CGFloat = Theme.Radius.pt6
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration, cornerRadius: cornerRadius) }

    private struct Pressed: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let cornerRadius: CGFloat
        @State private var isHovered = false
        var body: some View {
            configuration.label
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(Color.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.10 : isHovered ? 0.05 : 0))
                        .padding(.horizontal, -Theme.Spacing.pt6).padding(.vertical, -Theme.Spacing.pt3)
                }
                .scaleEffect(configuration.isPressed ? 0.985 : 1)
                .motion(.lively, value: configuration.isPressed).motion(.quick, value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}

extension View {
    /// Shows a row's further buttons while the pointer is on it, and always to someone who uses the keyboard or VoiceOver. The space stays,
    /// so that nothing moves.
    func shownOnHover(_ isHovered: Bool) -> some View { opacity(isHovered ? 1 : 0.35).motion(.quick, value: isHovered) }
}
