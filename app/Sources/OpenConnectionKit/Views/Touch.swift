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
        /// Until when a change of the layout still belongs to the opening, by the clock that only runs forward. Every growth of the fold moves it on.
        private var followsUntil: TimeInterval = 0
        /// Before the fold has grown at all there is nothing to measure a rest from.
        private var hasGrown = true
        /// The page grows in steps of its own. Until it has room for all of the fold the opening goes on, however long a busy Mac takes.
        private var pageIsShort = false
        private var isWatching = false
        /// Where the page stood last, and how long it was.
        private var stood: (top: CGFloat, length: CGFloat)?
        private static let rest: TimeInterval = 2
        private var now: TimeInterval { SystemClock().uptime() }
        func follow(_ number: Int) {
            guard number != openings else { return }
            openings = number
            (followsUntil, hasGrown) = (now + Self.rest, false)
            layoutChanged()
        }
        override func setFrameOrigin(_ origin: NSPoint) {
            super.setFrameOrigin(origin)
            layoutChanged()
        }
        override func setFrameSize(_ size: NSSize) {
            let grew = size.height > frame.height
            super.setFrameSize(size)
            if grew, !hasGrown || now < followsUntil { (followsUntil, hasGrown) = (now + Self.rest, true) }
            layoutChanged()
        }
        private func layoutChanged() {
            guard now < followsUntil || pageIsShort else { return }
            // Not from inside a layout, which scrolling would disturb.
            Task { [weak self] in
                self?.watch()
                self?.reveal()
            }
        }
        /// The page may get its new height after the fold has its own. A person who scrolls has taken over.
        private func watch() {
            guard !isWatching, let scroll = enclosingScrollView, let page = scroll.documentView else { return }
            isWatching = true
            page.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: NSView.frameDidChangeNotification, object: page)
            let byHand = NSScrollView.willStartLiveScrollNotification
            NotificationCenter.default.addObserver(self, selector: #selector(scrolledByHand), name: byHand, object: scroll)
            NotificationCenter.default.addObserver(self, selector: #selector(pageMoved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }
        /// The keyboard, the scroll bar and an old wheel tell nothing before they scroll. Following only ever moves down, so a page that goes up went
        /// by hand, unless it got shorter.
        @objc private func pageMoved() {
            guard let scroll = enclosingScrollView, let page = scroll.documentView else { return }
            let now = (top: scroll.contentView.bounds.minY, length: page.frame.height)
            if let stood, now.top < stood.top - 1, now.length >= stood.length { scrolledByHand() }
            stood = now
        }
        @objc private func pageChanged() { layoutChanged() }
        @objc private func scrolledByHand() { (followsUntil, hasGrown, pageIsShort) = (0, true, false) }
        /// As much of the fold as fits, with its own row still in sight.
        private func reveal() {
            guard let scroll = enclosingScrollView, let page = scroll.documentView else { return }
            let content = convert(bounds, to: page)
            pageIsShort = page.bounds.maxY < content.maxY - 1
            let step = Self.step(to: content, visible: scroll.documentVisibleRect, covered: scroll.contentInsets.top, end: page.bounds.maxY)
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
