import AppKit
import Clocks
import SwiftUI
import UniformTypeIdentifiers

/// Dragging: what can be picked up shows a small label under the pointer, and a place that takes it lights up and says what will happen.
/// Every drag has a menu item or a button that does the same, for the keyboard and for VoiceOver.
extension View {
    /// Lets the person pick this view up.
    func carries(_ item: Carried) -> some View { draggable(item) { CarriedLabel(item: item) } }

    /// The same for a row that the list it comes from does not take back.
    func carries(_ item: Carried, from mark: RowMark) -> some View {
        onDrag {
            mark.provider(item)
        } preview: {
            CarriedLabel(item: item)
        }
    }
    /// The same for a row of a `List` whose rows can be selected: `draggable` there would take the click that selects. The item is worked out
    /// when the row is picked up, not for every row that is drawn.
    func rowCarries(from mark: RowMark? = nil, _ item: @escaping () -> Carried) -> some View {
        itemProvider {
            let carried = item()
            if let mark { return mark.provider(carried) }
            let provider = NSItemProvider()
            provider.register(carried)
            return provider
        }
    }

    /// Takes what is dropped on this view. It lights up only for the kinds in `accepting`, and not for its `own` rows. `saying` stands on it
    /// while something hovers ("Block for Every App").
    func takes(
        _ saying: LocalizedStringKey, accepting: Set<Carried.Kind>, own: RowMark? = nil, isOff: Bool = false,
        cornerRadius: CGFloat = Theme.Radius.pt14, _ take: @escaping ([Carried]) -> Void
    ) -> some View { modifier(DropPlace(saying: saying, accepting: accepting, own: own, isOff: isOff, cornerRadius: cornerRadius, take: take)) }

    /// A sidebar row that opens while something is held over it, so that a drag can go on to that page, and may take the item itself.
    func opensUnderDrag(_ open: @escaping () -> Void, take: @escaping ([Carried]) -> Bool = { _ in false }) -> some View {
        modifier(SpringLoaded(open: open, take: take))
    }
}

extension Carried {
    /// The kinds of the app's own items, by their marks.
    static func kinds(marked has: (UTType) -> Bool) -> Set<Kind> {
        let marks: [(UTType, Kind)] = [(.openConnectionSite, .site), (.openConnectionApp, .app), (.openConnectionRules, .rules)]
        return Set(marks.filter { has($0.0) }.map(\.1))
    }
    /// What lies on the pasteboard of a drag, as far as it can be told before it is dropped; every kind when it cannot.
    static func kinds(on pasteboard: NSPasteboard) -> Set<Kind> {
        let own = kinds { pasteboard.types?.contains(NSPasteboard.PasteboardType($0.identifier)) == true }
        if !own.isEmpty { return own }
        let links = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).compactMap { Carried($0)?.kind }
        if !links.isEmpty { return Set(links) }
        if let text = pasteboard.string(forType: .string) { return Carried(text).map { [$0.kind] } ?? [] }
        return Set(Kind.allCases)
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
            case .site, .sites: Image(systemName: "globe")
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
        case .sites(let names): tr("%lld sites", count: names.count)
        case .rules(let ids, let text): ids.count == 1 ? text : tr("%lld rules", count: ids.count)
        case .file(let url): url.lastPathComponent
        }
    }
}

private struct DropPlace: ViewModifier {
    private static let types: [UTType] = [.openConnectionItem, .url, .fileURL, .plainText]
    let saying: LocalizedStringKey
    let accepting: Set<Carried.Kind>
    let own: RowMark?
    let isOff: Bool
    let cornerRadius: CGFloat
    let take: ([Carried]) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(of: Self.types, delegate: Delegate(accepting: accepting, own: own, isOff: isOff, isTargeted: $isTargeted, take: take))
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

    private struct Delegate: DropDelegate {
        let accepting: Set<Carried.Kind>
        let own: RowMark?
        let isOff: Bool
        @Binding var isTargeted: Bool
        let take: ([Carried]) -> Void

        func validateDrop(info: DropInfo) -> Bool {
            if isOff { return false }
            if let own, info.hasItemsConforming(to: [own.type]) { return false }
            let marked = Carried.kinds { info.hasItemsConforming(to: [$0]) }
            return !accepting.isDisjoint(with: marked.isEmpty ? Carried.kinds(on: NSPasteboard(name: .drag)) : marked)
        }
        func dropEntered(info: DropInfo) { isTargeted = true }
        func dropExited(info: DropInfo) { isTargeted = false }
        func performDrop(info: DropInfo) -> Bool {
            isTargeted = false
            let providers = info.itemProviders(for: DropPlace.types)
            guard !providers.isEmpty else { return false }
            Task { @MainActor [accepting, take] in
                var items: [Carried] = []
                for provider in providers { if let item = await Self.item(provider), accepting.contains(item.kind) { items.append(item) } }
                if !items.isEmpty { take(items) }
            }
            return true
        }
        private static func item(_ provider: NSItemProvider) async -> Carried? {
            await withCheckedContinuation { done in
                _ = provider.loadTransferable(type: Carried.self) { done.resume(returning: try? $0.get()) }
            }
        }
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
