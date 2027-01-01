import Foundation
import PolicyCore
import PolicyWire

/// The facts the blocklist inspector lists about one list, and how it names the list's origin.
enum BlocklistFacts {
    /// "1 entry" or "12,345 entries".
    static func entriesText(_ count: Int) -> String { tr(count: count, one: "1 entry", other: "%@ entries") }

    /// How much a list blocks, for its row: "29 sites". A list the service left out after crashes blocks nothing for now, and its entries are not
    /// here to be counted, so its row says when it comes back.
    static func sizeText(sites: Int, isPaused: Bool) -> String { isPaused ? pausedText : tr("%lld sites", count: sites) }
    static var pausedText: String { tr("Off until you update it or restart the Mac") }

    /// What the switch of a list does now, below it. Entries switched off one by one block nothing and are not counted. `notLoaded` is how many
    /// more entries only the service has.
    static func blockingText(entries: RuleList, notLoaded: Int = 0, enabled: Bool, isPaused: Bool) -> String {
        if isPaused {
            return tr("The background service kept stopping, so it left this list out. It comes back when you restart the Mac or update the list.")
        }
        let blocking = entries.count - entries.switchedOffIDs.count + notLoaded
        guard enabled, blocking > 0 else { return tr("No entry of this list is checked.") }
        return tr(
            count: blocking, one: "1 entry is blocked in every profile, except those below that switch it off.",
            other: "%@ entries are blocked in every profile, except those below that switch it off.")
    }

    /// Why the last update by the app failed. What the service fetches has its own status, which names a problem only while there is one.
    static func problem(meta: GroupMetadata?, online: SubscriptionInfo?) -> String? { online == nil ? meta?.lastError : nil }

    /// Where the list comes from: the shipped file, the web, an imported file or the person's own list. Only the service updates by itself, and
    /// only a list that is on and has a schedule.
    static func originText(builtIn: BuiltInBlocklist?, kind: GroupKind, online: SubscriptionInfo? = nil) -> String {
        if let builtIn { return tr("Built-in list") + " · blocklists/" + builtIn.id + ".txt" }
        switch kind {
        case .subscribed:
            let isScheduled = online.map { $0.descriptor.active && $0.descriptor.updateIntervalSeconds > 0 } ?? false
            return isScheduled ? tr("Online list, updates automatically") : tr("Online list")
        case .imported: return tr("Imported list")
        case .builtIn: return tr("Built-in list")
        case .local: return tr("Your own list")
        }
    }

    /// The Details section: address or file, how many entries (and how many were not loaded), how many are off or unapproved, when the list
    /// was last checked, how often its entries were used and when last. `notLoaded` is how many entries only the service has. `metadata` is what
    /// is written down about rules: most entries of a long list have nothing, and those are not gone through. `online` is what the service knows
    /// about a list it fetches: it looks for news by itself, and the app's own note of a check is old.
    static func rows(
        entries: RuleList, meta: GroupMetadata?, builtIn: BuiltInBlocklist?, notLoaded: Int?, isPaused: Bool = false, online: SubscriptionInfo? = nil,
        metadata: [String: RuleMetadata]
    ) -> [(String, String)] {
        var out: [(String, String)] = []
        if let url = meta?.subscriptionURL { out.append((tr("URL"), url)) }
        if let builtIn { out.append((tr("File"), "blocklists/" + builtIn.id + ".txt")) }
        let total = notLoaded.map { tr("%lld entries (not loaded)", count: entries.count + $0) } ?? entriesText(entries.count)
        out.append((tr("Total"), isPaused ? pausedText : total))
        out.append((tr("Disabled"), entriesText(entries.switchedOffIDs.count)))
        let known = entries.rules(withIDs: Set(metadata.keys)).compactMap { metadata[$0.id] }
        out.append((tr("New"), entriesText(known.count { !$0.approved })))
        let checked = online == nil ? meta?.lastChecked : online?.lastAttempt
        out.append((tr("Checked"), checked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("never")))
        let used = known.reduce(0) { $0 + $1.useCount }
        out.append((tr("Used"), tr("%@×", used.formatted())))
        if let last = known.compactMap(\.lastUsedAt).max() {
            out.append((tr("Last"), last.formatted(date: .abbreviated, time: .shortened)))
        }
        return out
    }
}
