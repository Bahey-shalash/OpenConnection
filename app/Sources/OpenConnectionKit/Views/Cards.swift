import SwiftUI
import PolicyCore

/// A titled block of a page: what it is about, an optional action on the right, and its content on a panel.
struct PageCard<Content: View, Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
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
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content()) { rows in
                    // By the row's own identity: by its place, the row below one that leaves took that row's name and stood there twice while it left.
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Divider() }
                        row.padding(.vertical, Theme.Spacing.pt8).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt4)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
        }
    }
}
extension PageCard where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.init(title, accessory: { EmptyView() }, content: content) }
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
            if AppName.isApp(path), let icon = IconCache.icon(forExecutable: path) {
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
    let place: String
    var size: CGFloat = 26
    var body: some View {
        HStack(spacing: 10) {
            AppIcon(path: path, size: size)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: AppName.of(path)).lineLimit(1)
                Text(verbatim: place).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A verdict in words with its symbol, so that colour is never the only sign.
struct AccessLabel: View {
    let access: AppAccess
    var body: some View {
        Label {
            Text(verbatim: access.title)
        } icon: {
            Image(systemName: access.action.symbol)
        }
        .foregroundStyle(access.action.tint).labelStyle(.titleAndIcon)
    }
}
