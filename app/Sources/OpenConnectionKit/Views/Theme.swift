import SwiftUI
import PolicyCore

/// Shared look for every window. The layout follows the reference screenshots (private research notes); the colors,
/// symbols and shapes are our own (SF Symbols only). Window files use these pieces instead of styling the same things twice.
enum Theme {
    static let cardCorner = Radius.pt10
    static let panelBackground = Color.secondary.opacity(0.10)
    static func bytes(_ count: UInt64) -> String { ByteFormat.file(count) }
}

/// Title card at the top of a list: a tinted symbol tile, the category name and a count line ("15 rules").
struct CategoryHeader: View {
    let title: String
    var subtitle: String?
    let symbol: String
    var tint: Color = .accentColor
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: Theme.FontSize.pt22, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(tint.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr(title)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.pt12)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(tint.opacity(0.25)))
    }
}

/// The inspector's empty state: a large symbol, a heading and an explanation of the selected category.
struct InfoPanel: View {
    var title = "Information"
    var symbol = "info.circle"
    let text: String
    /// Scrolls instead of growing: a vertically fixed-size text in an inspector column made the panel demand its fully
    /// wrapped height at the narrowest proposal (about 2900 points), which became the whole window's minimum height.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    Text(verbatim: tr(title)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                } icon: {
                    Image(systemName: symbol).font(.system(size: Theme.FontSize.pt26, weight: .light)).accessibilityHidden(true)
                }
                Text(verbatim: tr(text)).foregroundStyle(.secondary)
            }
            .padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Rounded outline label for a rule's group or profile ("iCloud Services").
struct PillBadge: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        Text(verbatim: text).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(tint)
            .padding(.horizontal, Theme.Spacing.pt7).padding(.vertical, Theme.Spacing.pt2)
            .overlay(Capsule().strokeBorder(tint.opacity(0.6)))
            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)  // the rule text next to it truncates first
            .help(Text(verbatim: text))  // a capped badge shortens its text
    }
}

/// Filled circle verdict mark used in rule rows and alerts.
struct VerdictGlyph: View {
    let action: Action
    var size: CGFloat = 16
    var body: some View {
        Image(systemName: action.symbol).symbolRenderingMode(.palette).foregroundStyle(.white, action.fill)
            .font(.system(size: size)).accessibilityLabel(Text(verbatim: action.title))
    }
}

/// Upload or download total in a tinted capsule ("↑ sent 724 MB").
struct TrafficCapsule: View {
    enum Direction {
        case sent, received
        /// What a screen reader calls the total, since the arrow and the colour say nothing to it.
        var spokenName: String { self == .sent ? tr("Sent") : tr("Received") }
    }
    let direction: Direction
    let bytes: UInt64
    var label: String?
    var body: some View {
        let tint = direction == .sent ? Theme.sent : Theme.received
        HStack(spacing: 6) {
            Image(systemName: direction == .sent ? "arrow.up" : "arrow.down").font(.body.weight(.bold))
            if let label { Text(verbatim: tr(label)).fixedSize() }
            Spacer(minLength: 4)
            // No moving digits here, nor in any other number that changes by itself: macOS draws every letter at each size it passes through and
            // keeps them all, which came to 9 MB more each minute with this window open.
            Text(verbatim: Theme.bytes(bytes)).font(.body.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .fixedSize(horizontal: label != nil, vertical: false)
        }
        .foregroundStyle(.white).padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt7)
        .background(tint, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9))
        .readsAs(direction.spokenName + " " + Theme.bytes(bytes))
    }
}

/// Two-part deny / allow switch shown next to a process or connection. `nil` state means "no rule yet" (both halves dim).
/// The Tab key passes over it: it stands in every row of a list.
struct AllowDenyChip: View {
    let allowed: Bool?
    var onChange: ((Bool) -> Void)?
    var body: some View {
        HStack(spacing: 0) {
            half(symbol: "xmark", active: allowed == false, tint: Theme.denyFill) { onChange?(false) }
            half(symbol: "checkmark", active: allowed == true, tint: Theme.allowFill) { onChange?(true) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.pt6))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.pt6).strokeBorder(Color.secondary.opacity(0.35)))
    }
    private func half(symbol: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.weight(.bold)).frame(width: 24, height: 22)
                .foregroundStyle(active ? .white : .secondary).background(active ? tint : .clear).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).disabled(onChange == nil)
    }
}

/// Settings form row: a trailing-aligned label, the control, and an optional explanation under the control.
struct SettingsRow<Control: View>: View {
    let label: String
    var detail: String?
    @ViewBuilder let control: () -> Control
    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(verbatim: tr(label) + ":").gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 4) {
                control()
                if let detail { Text(verbatim: tr(detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
    }
}

/// Collapsible section header with a tinted bar, as in the monitor inspector ("Connections", "Statistics").
struct SectionBar: View {
    let title: String
    @Binding var expanded: Bool
    var body: some View {
        Button {
            Motion.run(.quick) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).font(.caption.weight(.semibold)).accessibilityHidden(true)
                Text(verbatim: tr(title)).font(.callout.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.quiet).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt6)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(.isHeader)
        // In the name and not as a value: "Open Connections, button" sounded like what a click does.
        .named(tr(title), for: expanded ? tr("Expanded") : tr("Collapsed"))
    }
}

/// `.secondary` for what can also stand on a glass panel. macOS dims `.secondary` on glass to a contrast of 3.1, where small text needs 4.5.
struct QuietText: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        environment.standsOnGlass ? AnyShapeStyle(Color.primary.opacity(0.75)) : AnyShapeStyle(.secondary)
    }
}

extension ShapeStyle where Self == QuietText {
    static var quiet: QuietText { QuietText() }
}

extension EnvironmentValues {
    /// Set by `glassPanel` for everything on it.
    @Entry var standsOnGlass = false
}

extension View {
    /// For one cell in every row of a `Table` that can get long. A row of exactly the standard height (24 pt, one line of text) is never given back
    /// once it was on screen (macOS 27.3): scrolling a blocklist kept every row passed, hundreds of megabytes, and leaving the page then took seconds.
    /// This makes the row 26 pt, as the app icon does in History.
    func letsRowsBeReused() -> some View { frame(minHeight: 18) }

    /// A floating panel over the map: Liquid Glass on macOS 26, a translucent material before. The content brings the window's colour as its own
    /// ground: on clear glass the map's land and sea shone through small gray text (contrast 2.8 in the dark look, where 4.5 is needed). A tint of
    /// the glass is not enough, macOS drops it while the window is inactive. Small text on the panel uses `.quiet`.
    @ViewBuilder func glassPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        if #available(macOS 26, *) {
            background(Color(nsColor: .windowBackgroundColor).opacity(0.8)).clipShape(shape).glassEffect(.regular, in: shape).environment(\.standsOnGlass, true)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        }
    }
}
