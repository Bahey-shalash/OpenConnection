import SwiftUI
import PolicyCore

/// Shared look for every window. The layout follows the reference screenshots (private research notes); the colors,
/// symbols and shapes are our own (SF Symbols only). Window files use these pieces instead of styling the same things twice.
enum Theme {
    static let allow = Color.green
    static let deny = Color.red
    static let ask = Color.orange
    /// Upload / download, as in the monitor's traffic capsules and charts.
    static let sent = Color(red: 0.62, green: 0.38, blue: 0.86)
    static let received = Color(red: 0.25, green: 0.48, blue: 0.92)
    static let cardCorner: CGFloat = 10
    static let panelBackground = Color.secondary.opacity(0.10)
    static let rowSpacing: CGFloat = 6
    /// "0 B" rather than "Zero KB", otherwise the system's file-size style.
    static func bytes(_ count: UInt64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: Int64(clamping: count))
    }
}

/// Title card at the top of a list: a tinted symbol tile, the category name and a count line ("15 rules").
struct CategoryHeader: View {
    let title: String
    var subtitle: String?
    let symbol: String
    var tint: Color = .accentColor
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(tint.gradient, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tr(title)).font(.title2.weight(.semibold))
                if let subtitle { Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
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
                    Text(verbatim: tr(title)).font(.title2.weight(.semibold))
                } icon: {
                    Image(systemName: symbol).font(.system(size: 26, weight: .light))
                }
                Text(verbatim: tr(text)).foregroundStyle(.secondary)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Rounded outline label for a rule's group or profile ("iCloud Services").
struct PillBadge: View {
    let text: String
    var tint: Color = .secondary
    var body: some View {
        Text(verbatim: text).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(tint.opacity(0.6)))
            .fixedSize().layoutPriority(1)  // the rule text next to it truncates first
    }
}

/// Filled circle verdict mark used in rule rows and alerts.
struct VerdictGlyph: View {
    let action: Action
    var size: CGFloat = 16
    var body: some View {
        Image(systemName: action.symbol).symbolRenderingMode(.palette).foregroundStyle(.white, action.tint)
            .font(.system(size: size)).accessibilityLabel(Text(verbatim: action.title))
    }
}

/// Upload or download total in a tinted capsule ("↑ sent 724 MB").
struct TrafficCapsule: View {
    enum Direction { case sent, received }
    let direction: Direction
    let bytes: UInt64
    var label: String?
    var body: some View {
        let tint = direction == .sent ? Theme.sent : Theme.received
        HStack(spacing: 6) {
            Image(systemName: direction == .sent ? "arrow.up" : "arrow.down").font(.body.weight(.bold))
            if let label { Text(verbatim: tr(label)) }
            Spacer(minLength: 4)
            Text(verbatim: Theme.bytes(bytes)).font(.body.monospacedDigit().weight(.semibold))
        }
        .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
        .background(tint.opacity(0.75), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Two-part deny / allow switch shown next to a process or connection. `nil` state means "no rule yet" (both halves dim).
struct AllowDenyChip: View {
    let allowed: Bool?
    var onChange: ((Bool) -> Void)?
    var body: some View {
        HStack(spacing: 0) {
            half(symbol: "xmark", active: allowed == false, tint: Theme.deny) { onChange?(false) }
            half(symbol: "checkmark", active: allowed == true, tint: Theme.allow) { onChange?(true) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.35)))
    }
    private func half(symbol: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.weight(.bold)).frame(width: 22, height: 18)
                .foregroundStyle(active ? .white : .secondary).background(active ? tint : .clear)
        }
        .buttonStyle(.plain).disabled(onChange == nil)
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
            withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).font(.caption.weight(.semibold))
                Text(verbatim: tr(title)).font(.callout.weight(.medium))
                Spacer()
            }
            .foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// A floating panel over the map: Liquid Glass on macOS 26, a translucent material before.
    @ViewBuilder func glassPanel(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26, *) {
            clipShape(RoundedRectangle(cornerRadius: cornerRadius)).glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        }
    }
}
