import SwiftUI
import PolicyCore

/// A titled block of a page: what it is about, an optional action on the right, and its content on a panel.
struct PageCard<Content: View, Accessory: View>: View {
    let title: String
    /// Rows are made when they are scrolled to. For a card with many of them.
    let lazy: Bool
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content
    init(_ title: String, lazy: Bool = false, @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.lazy = lazy
        self.accessory = accessory
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: tr(title)).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                accessory()
            }.frame(minHeight: 24)  // a card with a button and one without start at the same height
            Group {
                if lazy {
                    LazyVStack(alignment: .leading, spacing: 0) { rows }
                } else {
                    VStack(alignment: .leading, spacing: 0) { rows }
                }
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt4)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
        }
        .onePart()
    }
    private var rows: some View {
        Group(subviews: content()) { rows in
            // By the row's own identity: by its place, the row below one that leaves took that row's name and stood there twice while it left.
            ForEach(rows) { row in
                if row.id != rows.first?.id { Divider() }
                row.padding(.vertical, Theme.Spacing.pt8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
extension PageCard where Accessory == EmptyView {
    init(_ title: String, lazy: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, lazy: lazy, accessory: { EmptyView() }, content: content)
    }
}

/// What a card says when it has nothing to list.
struct EmptyRow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: tr(text)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// The icon of the app a program belongs to. A program without one gets a neutral tile, so that a list stays aligned.
struct AppIcon: View {
    let path: String
    var size: CGFloat = 28
    var body: some View {
        Group {
            // A part of macOS with a plain name has no icon of its own: Apple's mark says more than the empty one.
            if AppName.isApp(path), AppName.fileBehindPlainName(path) == nil, let icon = IconCache.icon(forExecutable: path) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: AppName.kind(path) == .partOfMacOS ? "apple.logo" : AppName.kind(path) == .tool ? "terminal.fill" : "app.fill")
                    .font(.system(size: size * 0.46, weight: .medium)).foregroundStyle(.white).frame(width: size * 0.86, height: size * 0.86)
                    .background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: size * 0.2))
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// "Safari → apple.com" as two lines: the app and the place, with the icon in front.
struct AppAndPlace: View {
    let path: String
    /// Instead of the app's own name.
    var name: String?
    let place: String
    var size: CGFloat = 26
    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: path, size: size)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name ?? AppName.of(path)).lineLimit(1)
                Text(verbatim: place).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Cards of one width, as many beside each other as fit. SwiftUI's lazy grid is made for long lists: VoiceOver stops at it, says no more than
/// "grid", and has to be told to go in.
struct AsManyColumns: Layout {
    let narrowest: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? narrowest
        let heights = rowHeights(width: width, subviews)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let (count, each) = columns(in: bounds.width)
        var top = bounds.minY
        for (row, height) in rowHeights(width: bounds.width, subviews).enumerated() {
            for (column, card) in subviews.dropFirst(row * count).prefix(count).enumerated() {
                card.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (each + spacing), y: top), proposal: ProposedViewSize(width: each, height: nil))
            }
            top += height + spacing
        }
    }
    private func columns(in width: CGFloat) -> (count: Int, each: CGFloat) {
        let count = max(1, Int((width + spacing) / (narrowest + spacing)))
        return (count, max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count)))
    }
    private func rowHeights(width: CGFloat, _ cards: Subviews) -> [CGFloat] {
        let (count, each) = columns(in: width)
        return stride(from: 0, to: cards.count, by: count).map { first in
            cards.dropFirst(first).prefix(count).map { $0.sizeThatFits(ProposedViewSize(width: each, height: nil)).height }.max() ?? 0
        }
    }
}

/// Controls side by side, or one under the other where they are wider than their place. A row that insists on its width pushes the whole
/// inspector, and the sidebar with it, over the edge of the window.
struct FittingRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { content() }
            VStack(alignment: .leading) { content() }
        }
    }
}
