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
    /// With `address`, a web address from another app that it matches goes there whole, before it is read as the name of a site.
    func takes(
        _ saying: LocalizedStringKey, accepting: Set<Carried.Kind>, own: RowMark? = nil, isOff: Bool = false,
        cornerRadius: CGFloat = Theme.Radius.pt14, address: AddressDrop? = nil, _ take: @escaping ([Carried]) -> Void
    ) -> some View {
        modifier(DropPlace(saying: saying, accepting: accepting, own: own, isOff: isOff, cornerRadius: cornerRadius, address: address, take: take))
    }

    /// A sidebar row that opens while something is held over it that its page can take, so that a drag can go on there. What the row `takes`
    /// can be dropped on the row itself: only then does it light up. Nothing happens for anything else. `address` is as in `takes`.
    func opensUnderDrag(
        for kinds: Set<Carried.Kind>, open: @escaping () -> Void, takes: Set<Carried.Kind> = [], isOff: Bool = false, address: AddressDrop? = nil,
        _ take: @escaping ([Carried]) -> Void = { _ in }
    ) -> some View { modifier(SpringLoaded(kinds: kinds, open: open, takes: isOff ? [] : takes, address: isOff ? nil : address, take: take)) }
}

/// What a place does with a whole web address, and which ones it wants.
struct AddressDrop {
    var matches: (URL) -> Bool
    var take: (URL) -> Void

    /// The address of a list, which is offered as a list: the site it comes from would be blocked otherwise.
    static func list(_ offer: @escaping (_ address: String) -> Void) -> AddressDrop {
        AddressDrop(matches: ListAddress.isList, take: { offer($0.absoluteString) })
    }
    @MainActor func wanted(on pasteboard: NSPasteboard) -> URL? { Carried.webAddress(on: pasteboard).flatMap { matches($0) ? $0 : nil } }
    /// Takes the address that was dropped, when this place wants it whole.
    @MainActor func took(from pasteboard: NSPasteboard) -> Bool {
        guard let url = wanted(on: pasteboard) else { return false }
        take(url)
        // A question about the address follows, and it would open behind the browser.
        NSApp.activate()
        return true
    }
}

extension Carried {
    /// The web address another app put there, as it is. nil for the app's own items.
    static func webAddress(on pasteboard: NSPasteboard) -> URL? {
        guard kinds(marked: { pasteboard.types?.contains(NSPasteboard.PasteboardType($0.identifier)) == true }).isEmpty else { return nil }
        let links = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        return links.lazy.compactMap { ListAddress.web($0.absoluteString) }.first ?? pasteboard.string(forType: .string).flatMap(ListAddress.web)
    }
    /// The kinds of the app's own items, by their marks.
    static func kinds(marked has: (UTType) -> Bool) -> Set<Kind> {
        let marks: [(UTType, Kind)] = [(.openConnectionSite, .site), (.openConnectionApp, .app), (.openConnectionRules, .rules)]
        return Set(marks.filter { has($0.0) }.map(\.1))
    }
    /// What lies on the pasteboard of a drag, as far as it can be told before it is dropped; every kind when it cannot.
    static func kinds(on pasteboard: NSPasteboard) -> Set<Kind> {
        let own = kinds { pasteboard.types?.contains(NSPasteboard.PasteboardType($0.identifier)) == true }
        if !own.isEmpty { return own }
        if let items = items(on: pasteboard) { return Set(items.map(\.kind)) }
        return Set(Kind.allCases)
    }
    /// What another app put there. Links and files come first: a file also offers its name as text. nil when there is neither a link nor text.
    static func items(on pasteboard: NSPasteboard) -> [Carried]? {
        let links = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).compactMap { Carried($0) }
        if !links.isEmpty { return links }
        return pasteboard.string(forType: .string).map { text in Carried(text).map { [$0] } ?? [] }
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

/// What hovers over a place, and what was dropped on it.
private extension DropInfo {
    static let types: [UTType] = [.openConnectionItem, .url, .fileURL, .plainText]

    @MainActor var kinds: Set<Carried.Kind> {
        let marked = Carried.kinds { hasItemsConforming(to: [$0]) }
        return marked.isEmpty ? Carried.kinds(on: NSPasteboard(name: .drag)) : marked
    }
    /// Reads what was dropped and hands on what is of these kinds. What another app put on the pointer is read here and now, from where its kind
    /// was read while it hovered: macOS takes it back once the drop has ended, and asked for later, a file from the Finder arrived as nothing.
    @MainActor func read(_ kinds: Set<Carried.Kind>, _ take: @escaping ([Carried]) -> Void) -> Bool {
        if Carried.kinds(marked: { hasItemsConforming(to: [$0]) }).isEmpty, let items = Carried.items(on: NSPasteboard(name: .drag)) {
            let wanted = items.filter { kinds.contains($0.kind) }
            if !wanted.isEmpty { take(wanted) }
            return !wanted.isEmpty
        }
        let providers = itemProviders(for: Self.types)
        guard !providers.isEmpty else { return false }
        let arrivals = Arrivals(expected: providers.count) { items in
            let wanted = items.filter { kinds.contains($0.kind) }
            if !wanted.isEmpty { take(wanted) }
        }
        for (place, provider) in providers.enumerated() {
            _ = provider.loadTransferable(type: Carried.self) { result in
                let item = try? result.get()
                Task { @MainActor in arrivals.arrived(item, at: place) }
            }
        }
        return true
    }
}

private struct DropPlace: ViewModifier {
    let saying: LocalizedStringKey
    let accepting: Set<Carried.Kind>
    let own: RowMark?
    let isOff: Bool
    let cornerRadius: CGFloat
    let address: AddressDrop?
    let take: ([Carried]) -> Void
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(
                of: DropInfo.types,
                delegate: Delegate(accepting: accepting, own: own, isOff: isOff, address: address, isTargeted: $isTargeted, take: take)
            )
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
        let address: AddressDrop?
        @Binding var isTargeted: Bool
        let take: ([Carried]) -> Void

        func validateDrop(info: DropInfo) -> Bool {
            if isOff { return false }
            if let own, info.hasItemsConforming(to: [own.type]) { return false }
            if address?.wanted(on: NSPasteboard(name: .drag)) != nil { return true }
            return !accepting.isDisjoint(with: info.kinds)
        }
        func dropEntered(info: DropInfo) { isTargeted = true }
        func dropExited(info: DropInfo) { isTargeted = false }
        func performDrop(info: DropInfo) -> Bool {
            isTargeted = false
            return address?.took(from: NSPasteboard(name: .drag)) == true || info.read(accepting, take)
        }
    }
}

private struct SpringLoaded: ViewModifier {
    /// As long as the Finder waits before a folder opens under a drag.
    private static let wait: TimeInterval = 0.7
    private let clock: any WallClock = SystemClock()
    let kinds: Set<Carried.Kind>
    let open: () -> Void
    let takes: Set<Carried.Kind>
    let address: AddressDrop?
    let take: ([Carried]) -> Void
    @State private var hover: Hover?

    /// Something is over the row: it may be dropped here, or only waits for the page to open.
    enum Hover { case takes, opens }

    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .onDrop(of: DropInfo.types, delegate: Delegate(kinds: kinds, takes: takes, address: address, hover: $hover, take: take))
            .background {
                if let hover {
                    RoundedRectangle(cornerRadius: Theme.Radius.pt6).fill(Color.accentColor.opacity(hover == .takes ? 0.25 : 0))
                        .strokeBorder(Color.accentColor.opacity(hover == .takes ? 0 : 0.6)).padding(.horizontal, -Theme.Spacing.pt6)
                        .padding(.vertical, -Theme.Spacing.pt4)
                }
            }
            .motion(.quick, value: hover)
            .sensoryFeedback(.alignment, trigger: hover) { _, now in now == .takes }
            .task(id: hover) {
                guard hover != nil, (try? await clock.sleep(for: Self.wait)) != nil else { return }
                open()
            }
    }

    private struct Delegate: DropDelegate {
        let kinds: Set<Carried.Kind>
        let takes: Set<Carried.Kind>
        let address: AddressDrop?
        @Binding var hover: Hover?
        let take: ([Carried]) -> Void

        func validateDrop(info: DropInfo) -> Bool { !kinds.union(takes).isDisjoint(with: info.kinds) }
        func dropEntered(info: DropInfo) { hover = takes.isDisjoint(with: info.kinds) ? .opens : .takes }
        func dropExited(info: DropInfo) { hover = nil }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: hover == .takes ? .copy : .cancel) }
        func performDrop(info: DropInfo) -> Bool {
            hover = nil
            return address?.took(from: NSPasteboard(name: .drag)) == true || info.read(takes, take)
        }
    }
}
