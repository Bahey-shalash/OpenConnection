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
        .buttonStyle(PressableRow())  // VoiceOver knows it as a fold, and says by itself whether it is open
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
    /// Shows a row's further buttons in full while the pointer or the keyboard is on it, and faint otherwise, so that they can always be found.
    /// The space stays, so that nothing moves.
    func shownOnHover(_ isHovered: Bool, hasFocus: Bool = false) -> some View { modifier(ShownOnHover(isHovered: isHovered, hasFocus: hasFocus)) }
}

struct ShownOnHover: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let isHovered: Bool
    let hasFocus: Bool
    /// Someone who asked for more contrast gets no faint buttons.
    static func opacity(isHovered: Bool, hasFocus: Bool, contrast: ColorSchemeContrast) -> Double {
        isHovered || hasFocus || contrast == .increased ? 1 : 0.35
    }
    func body(content: Content) -> some View {
        content.opacity(Self.opacity(isHovered: isHovered, hasFocus: hasFocus, contrast: contrast)).motion(.quick, value: isHovered || hasFocus)
    }
}
