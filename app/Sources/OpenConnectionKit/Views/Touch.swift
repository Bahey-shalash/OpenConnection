import AppKit
import Clocks
import SwiftUI

/// How things answer the pointer: a row that can be clicked lights up under it, gives way while it is pressed and springs back.

/// A fold whose whole row opens it, the words as well as the arrow. What it opens comes into view.
struct WholeRowDisclosure: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View { Fold(configuration: configuration) }
}
private struct Fold: View {
    let configuration: DisclosureGroupStyleConfiguration
    /// How often it was opened while it was on screen.
    @State private var openings = 0
    var body: some View {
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
        .onChange(of: configuration.isExpanded) { _, isOpen in if isOpen { openings += 1 } }
        if configuration.isExpanded { configuration.content.background { UnfoldReveal(openings: openings) }.transition(.card) }
    }
}
/// Scrolls the page along while a fold at its lower edge opens. Without this only the arrow turned there, and nothing seemed to happen.
struct UnfoldReveal: NSViewRepresentable {
    /// A new number follows the opening once. A fold that is open when its page appears moves nothing.
    let openings: Int

    func makeNSView(context: Context) -> Follower { Follower() }
    func updateNSView(_ view: Follower, context: Context) { view.follow(openings) }

    final class Follower: NSView {
        private var openings = 0
        func follow(_ number: Int) {
            guard number != openings else { return }
            openings = number
            Task { [weak self] in
                // Once the page has its new height, and again when the fold has come to rest, for one whose height grew on the way.
                for wait in [0.02, 0.3] {
                    guard (try? await SystemClock().sleep(for: wait)) != nil else { return }
                    self?.reveal()
                }
            }
        }
        /// As much of the fold as fits, with its own row still in sight.
        private func reveal() {
            guard let scroll = enclosingScrollView, let page = scroll.documentView else { return }
            let step = Self.step(
                to: convert(bounds, to: page), visible: scroll.documentVisibleRect, covered: scroll.contentInsets.top, end: page.bounds.maxY)
            if step > 1 { Motion.scroll(scroll, by: step) }
        }
        /// How far the page moves up for what a fold opened: `covered` points on top lie under a toolbar, and the page ends at `end`.
        static func step(to content: CGRect, visible: CGRect, covered: CGFloat, end: CGFloat) -> CGFloat {
            let hidden = min(content.maxY + 12, end) - visible.maxY
            let ownRow: CGFloat = 44
            return max(0, min(hidden, content.minY - ownRow - visible.minY - covered))
        }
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
