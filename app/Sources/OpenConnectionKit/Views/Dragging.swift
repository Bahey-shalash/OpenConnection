import Clocks
import SwiftUI

/// Dragging: what can be picked up shows a small label under the pointer, and a place that takes it lights up and says what will happen.
/// Every drag has a menu item or a button that does the same, for the keyboard and for VoiceOver.
extension View {
    /// Lets the person pick this view up.
    func carries(_ item: Carried) -> some View { draggable(item) { CarriedLabel(item: item) } }

    /// The same for a row of a `List` whose rows can be selected: `draggable` there would take the click that selects.
    func rowCarries(_ item: Carried) -> some View {
        itemProvider {
            let provider = NSItemProvider()
            provider.register(item)
            return provider
        }
    }

    /// Takes what is dropped on this view. `saying` stands on it while something hovers ("Block for Every App"); `take` returns whether the
    /// items were of use.
    func takes(_ saying: LocalizedStringKey, isOff: Bool = false, cornerRadius: CGFloat = Theme.Radius.pt14, _ take: @escaping ([Carried]) -> Bool)
        -> some View
    { modifier(DropPlace(saying: saying, isOff: isOff, cornerRadius: cornerRadius, take: take)) }

    /// A sidebar row that opens while something is held over it, so that a drag can go on to that page, and may take the item itself.
    func opensUnderDrag(_ open: @escaping () -> Void, take: @escaping ([Carried]) -> Bool = { _ in false }) -> some View {
        modifier(SpringLoaded(open: open, take: take))
    }
}

/// What is under the pointer while dragging.
private struct CarriedLabel: View {
    let item: Carried
    var body: some View {
        Label {
            Text(verbatim: title).lineLimit(1)
        } icon: {
            switch item {
            case .app(let path): AppIcon(path: path, size: 18)
            case .site: Image(systemName: "globe")
            case .rules: Image(systemName: "checklist")
            case .file: Image(systemName: "doc")
            }
        }
        .font(.callout.weight(.medium)).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt6)
        .background(.regularMaterial, in: Capsule())
    }
    private var title: String {
        switch item {
        case .app(let path): AppName.ofProcess(path)
        case .site(let name): name
        case .rules(let ids, let text): ids.count == 1 ? text : tr("%lld rules", count: ids.count)
        case .file(let url): url.lastPathComponent
        }
    }
}

private struct DropPlace: ViewModifier {
    let saying: LocalizedStringKey
    let isOff: Bool
    let cornerRadius: CGFloat
    let take: ([Carried]) -> Bool
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .dropDestination(for: Carried.self) { items, _ in
                !isOff && take(items)
            } isTargeted: {
                isTargeted = $0 && !isOff
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(Color.accentColor.opacity(0.10))
                        .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.accentColor, lineWidth: 2) }
                        .overlay(alignment: .bottom) {
                            Text(saying).font(.callout.weight(.medium)).foregroundStyle(.white)
                                .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt5)
                                .background(Color.accentColor, in: Capsule()).padding(Theme.Spacing.pt10).fixedSize()
                        }
                        .allowsHitTesting(false).transition(.opacity)
                }
            }
            .scaleEffect(isTargeted ? 1.008 : 1)
            .motion(.lively, value: isTargeted)
            .sensoryFeedback(.alignment, trigger: isTargeted) { _, now in now }
    }
}

private struct SpringLoaded: ViewModifier {
    /// As long as the Finder waits before a folder opens under a drag.
    private static let wait: TimeInterval = 0.7
    private let clock: any WallClock = SystemClock()
    let open: () -> Void
    let take: ([Carried]) -> Bool
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .dropDestination(for: Carried.self) { items, _ in
                take(items)
            } isTargeted: {
                isTargeted = $0
            }
            .background {
                if isTargeted {
                    RoundedRectangle(cornerRadius: Theme.Radius.pt6).fill(Color.accentColor.opacity(0.25)).padding(.horizontal, -Theme.Spacing.pt6)
                        .padding(.vertical, -Theme.Spacing.pt4)
                }
            }
            .motion(.quick, value: isTargeted)
            .sensoryFeedback(.alignment, trigger: isTargeted) { _, now in now }
            .task(id: isTargeted) {
                guard isTargeted, (try? await clock.sleep(for: Self.wait)) != nil else { return }
                open()
            }
    }
}
