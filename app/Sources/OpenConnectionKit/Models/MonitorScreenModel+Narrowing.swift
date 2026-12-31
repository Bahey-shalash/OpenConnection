import Foundation
import PolicyWire

/// What narrows the Map, the way back out of it, and how a link from another page narrows it.
extension MonitorScreenModel {
    /// The range the app starts with. A shorter one leaves things out on purpose; a longer one does not.
    private static var usualRange: MonitorRange { AppSettings.Monitor().range }
    private var isRangeShortened: Bool { Self.order(range) < Self.order(Self.usualRange) }
    private static func order(_ range: MonitorRange) -> Int { MonitorRange.allCases.firstIndex(of: range) ?? 0 }

    /// What leaves connections out right now, in words, in the order of the screen. Empty: nothing to reset.
    public var narrowedBy: [String] {
        var words: [String] = []
        let places = geo.markers.filter { geo.selection.contains($0.id) }.map(\.title)
        if places.count == 1 { words.append(places[0]) } else if geo.hasSelection { words.append(tr("%lld places", count: geo.selection.count)) }
        if onlyPrivateRelay { words.append(tr("Private Relay")) }
        if filter != .all { words.append(filter.title) }
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { words.append("“\(text)”") }
        if isRangeShortened { words.append(range.title) }
        if !includeLocalNetwork { words.append(tr("No local network")) }
        return words
    }
    /// Whether "Reset" in an empty list has anything to widen.
    public var canWiden: Bool { !narrowedBy.isEmpty || range != .all }

    /// Clears every filter, the search and the picked places. When that still leaves nothing, the time range opens up too.
    public func reset() {
        filter = .all
        onlyPrivateRelay = false
        search = ""
        geo.clearSelection()
        if !includeLocalNetwork { includeLocalNetwork = true }
        if isRangeShortened {
            range = Self.usualRange
            // Only the shorter range is loaded, so whether the usual one is empty shows after the next load.
            if feed.hasSource { return openUpAfterLoading() }
        }
        if records.isEmpty { range = .all }
    }
    private func openUpAfterLoading() {
        let wanted = asked
        Task {
            await refresh()
            // What was narrowed meanwhile stays as it was chosen.
            if asked == wanted, !geo.hasSelection, records.isEmpty { range = .all }
        }
    }

    /// One step out: the selected row gives way to the row above it, and with no row the picked places are let go.
    public func goUp(_ list: inout MonitorListState, rows: [MonitorRow]) {
        if !list.goUp(rows) { geo.clearSelection() }
    }

    /// Narrows the Map page to a site, an app, or both, as a link from another page asks: the map, or the single connections in the log.
    public func show(site: String?, app: String?, lastSeen: Date?, asLog: Bool, now: Date) {
        filter = .all
        onlyPrivateRelay = false
        // What is asked for may be on the local network, which a switch left off would hide.
        if !includeLocalNetwork { includeLocalNetwork = true }
        geo.clearSelection()
        search = site ?? app ?? ""
        // "What did it do last night" needs a day at least, and what is asked for has to be inside the range.
        var wanted = asLog && Self.order(range) < Self.order(.day) ? MonitorRange.day : range
        if let lastSeen {
            let age = now.timeIntervalSince(lastSeen)
            while let seconds = wanted.seconds, seconds < age, Self.order(wanted) + 1 < MonitorRange.allCases.count {
                wanted = MonitorRange.allCases[Self.order(wanted) + 1]
            }
        }
        if wanted != range { range = wanted }
        if asLog { setLogShown(true) } else { setMapShown(true) }
        page.list.selection = nil
        page.list.selectWhenThere([app.map(AppName.ofProcess), site].compactMap { $0 })
    }
}
