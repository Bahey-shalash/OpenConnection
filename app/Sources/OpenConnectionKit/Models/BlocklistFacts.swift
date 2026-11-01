import Foundation
import PolicyCore

/// The facts the blocklist inspector lists about one list, and how it names the list's origin.
enum BlocklistFacts {
    /// "1 entry" or "12,345 entries".
    static func entriesText(_ count: Int) -> String { tr(count: count, one: "1 entry", other: "%@ entries") }

    /// Where the list comes from: the shipped file, the web, an imported file or the person's own list.
    static func originText(builtIn: BuiltInBlocklist?, kind: GroupKind) -> String {
        if let builtIn { return tr("Built-in list") + " · blocklists/" + builtIn.id + ".txt" }
        switch kind {
        case .subscribed: return tr("Online list, updates automatically")
        case .imported: return tr("Imported list")
        case .builtIn: return tr("Built-in list")
        case .local: return tr("Your own list")
        }
    }

    /// The Details section: address or file, how many entries (and how many were not loaded), how many are off or unapproved, when the list
    /// was last checked, how often its entries were used and when last. `notLoaded` is how many entries the service left out of a reply.
    static func rows(
        entries: [Rule], meta: GroupMetadata?, builtIn: BuiltInBlocklist?, notLoaded: Int?, metadata: (String) -> RuleMetadata
    ) -> [(String, String)] {
        var out: [(String, String)] = []
        if let url = meta?.subscriptionURL { out.append((tr("URL"), url)) }
        if let builtIn { out.append((tr("File"), "blocklists/" + builtIn.id + ".txt")) }
        out.append(
            (
                tr("Total"),
                notLoaded.map { tr("%lld entries (not loaded: the service reply was too large)", count: entries.count + $0) }
                    ?? entriesText(entries.count)
            ))
        out.append((tr("Disabled"), entriesText(entries.filter { $0.enabled == false }.count)))
        out.append((tr("Unapproved"), entriesText(entries.filter { !metadata($0.id).approved }.count)))
        out.append((tr("Checked"), meta?.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("never")))
        let used = entries.reduce(0) { $0 + metadata($1.id).useCount }
        out.append((tr("Used"), tr("%@×", used.formatted())))
        if let last = entries.compactMap({ metadata($0.id).lastUsedAt }).max() {
            out.append((tr("Last"), last.formatted(date: .abbreviated, time: .shortened)))
        }
        return out
    }
}
