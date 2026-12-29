import Foundation
import Observation
import PolicyCore

extension RuleSidebarItem {
    public var isBlocklist: Bool { if case .blocklist = self { true } else { false } }
    /// Lists that the query already orders by date. They are never clustered by process.
    public var isDateOrdered: Bool { self == .recentlyUsed || self == .recentChanges }
    /// The group a rule created in this list joins.
    public var groupForNewRule: String? { if case .group(let g) = self { g } else { nil } }
    /// The profile a rule created in this list joins.
    public var profileForNewRule: String? { if case .profile(let p) = self { p } else { nil } }

    /// Whether the list has a row of controls over it, given how many rows it shows.
    public func hasControls(count: Int) -> Bool {
        switch self {
        case .recentChanges, .blocklist: true
        case .unapproved, .temporary: count > 0
        case .maintenance(let k): k == .unused || (count > 0 && k != .noIdentityCheck)
        case .suggestion: count > 0
        default: false
        }
    }
    /// The date a list orders by, shown on its rows.
    public func listedDate(of meta: RuleMetadata) -> Date? { self == .recentlyUsed ? meta.lastUsedAt : self == .recentChanges ? meta.modifiedAt : nil }

    public var emptyTitle: String {
        switch self {
        case .unapproved: tr("Nothing waits for review")
        case .temporary: tr("No temporary rules")
        case .denied: tr("No rule blocks anything")
        case .maintenance, .suggestion: tr("Nothing to clean up")
        case .recentChanges: tr("No changes this week")
        case .recentlyUsed: tr("No rule was used this week")
        case .blocklist: tr("This blocklist is empty")
        case .group: tr("This group has no rules")
        case .profile: tr("This profile has no rules")
        default: tr("No rules in this list")
        }
    }
    public var emptyHint: String {
        switch self {
        case .unapproved: tr("Rules you create from alerts are listed here until you approve them.")
        case .temporary: tr("Choose a time limit in a rule or an alert to create one.")
        case .group, .profile: tr("Create a rule while this is selected to add it here.")
        case .blocklist: tr("Import a file with one server per line.")
        default: ""
        }
    }
    /// The count under a list's title: rules, or entries for a blocklist.
    public func countText(_ count: Int) -> String {
        if isBlocklist { return count == 1 ? tr("1 entry") : "\(count.formatted()) " + tr("entries") }
        return count == 0 ? tr("No rules") : count == 1 ? tr("1 rule") : "\(count.formatted()) " + tr("rules")
    }
}

/// What the Rules screen asks of the rules: the rows of a list and the composed actions (an edit, then whatever follows it). What the
/// screen has open or typed stays with the view, so it resets when the view goes.
@MainActor @Observable public final class RulesScreenModel {
    private let repository: RuleRepository
    private let settings: SettingsStore
    private let simulation: Simulation
    private let controls: QuickControls
    private let currentUserID: UInt32

    public init(repository: RuleRepository, settings: SettingsStore, simulation: Simulation, controls: QuickControls, currentUserID: UInt32) {
        self.repository = repository
        self.settings = settings
        self.simulation = simulation
        self.controls = controls
        self.currentUserID = currentUserID
    }

    // MARK: the list

    /// The list: `RuleQuery`, then the filter, the rows, the entry filter and the sort.
    public func rows(item: RuleSidebarItem, search: String, changeKind: RecentChangeKind, unusedPeriod: UnusedPeriod, query: RuleListQuery) -> [RuleRow] {
        let rules = RuleQuery.rules(in: repository, item: item, search: search, changeKind: changeKind, unusedPeriod: unusedPeriod)
        let rows = query.filtered(rules, item: item, currentUserID: currentUserID).map(row)
        return query.arranged(rows, item: item)
    }
    private func row(_ r: Rule) -> RuleRow {
        RuleRow(
            rule: r, meta: repository.metadata(for: r.id), active: repository.isActive(r), groupName: r.groupID.map(repository.groupName),
            profileName: r.profileID.flatMap { id in repository.profiles.first { $0.id == id }?.name }, now: repository.now)
    }
    /// What the window calls a list.
    public func title(_ item: RuleSidebarItem) -> String {
        switch item {
        case .group(let id), .blocklist(let id): repository.groupName(id)
        case .profile(let id): id.flatMap { id in repository.profiles.first { $0.id == id }?.name } ?? tr("Effective in all profiles")
        default: item.title
        }
    }
    /// What the list's title card calls it.
    public func headerTitle(_ item: RuleSidebarItem) -> String {
        switch item {
        case .all: tr("All Rules")
        case .active: tr("Active Rules")
        case .denied: tr("Blocking Rules")
        case .recentlyUsed: tr("Recently Used Rules")
        case .recentChanges: tr("Recent Changes")
        case .unapproved: tr("Unapproved Rules")
        case .temporary: tr("Temporary Rules")
        default: title(item)
        }
    }
    /// The date text on a row of a list ordered by date.
    public func dateText(_ row: RuleRow, item: RuleSidebarItem) -> String? {
        item.listedDate(of: row.meta).map { $0.formatted(.relative(presentation: .named)) }
    }

    // MARK: selection

    /// The rows an action on the list applies to: the selection, or the whole list without one.
    public static func targets(selection: Set<String>, list: [RuleRow]) -> [String] { selection.isEmpty ? list.map(\.id) : Array(selection) }
    public func hasUnapproved(_ ids: Set<String>) -> Bool { ids.contains { !repository.metadata(for: $0).approved } }
    /// Selecting rules approves them when the Advanced setting asks for it.
    public func selectionChanged(_ ids: Set<String>) {
        if settings.settings.advanced.approveRulesAutomatically { repository.approve(ruleIDs: ids.filter { !repository.metadata(for: $0).approved }) }
    }
    /// Approves the selected rule and returns the selection to move to, through the rows the user sees: the toolbar filter and the sort
    /// apply (BUG-CFG-04). nil with nothing selected.
    public func approveAndNext(selection: Set<String>, visible: [RuleRow]) -> Set<String>? {
        guard let current = selection.first else { return nil }
        repository.approve(ruleIDs: [current])
        let next = RuleReviewQueue.next(after: current, in: visible.map(\.id)) { !repository.metadata(for: $0).approved }
        return next.map { [$0] } ?? []
    }

    // MARK: actions

    public func setEnabled(_ on: Bool, rule id: String) throws {
        try repository.setEnabled(on, ruleIDs: [id])
        simulation.refresh()
    }
    public func delete(_ ids: [String]) throws {
        try repository.delete(ruleIDs: ids)
        simulation.refresh()
    }
    public func makeExpiredPermanent(_ ids: [String]) throws {
        for id in ids { try repository.makeExpiredPermanent(id) }
        simulation.refresh()
    }
    public func makeSuggestedPermanent(_ ids: [String]) throws {
        try repository.makePermanent(ruleIDs: ids)
        simulation.refresh()
    }
    public func loadExamples() throws {
        try SampleData.load(into: repository)
        simulation.refresh()
    }
    /// A rule was saved in the editor.
    public func ruleEdited() { simulation.refresh() }
    /// Adds a file's lines to a blocklist and says what happened in the app's notice.
    public func importBlocklist(from url: URL, into groupID: String) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let r = try repository.importBlocklist(Data(contentsOf: url), name: repository.groupName(groupID), into: groupID)
        controls.notice = ImportNotice.text(imported: r.imported, rejected: r.rejectedLines.count)
    }
}

/// What the notice says after entries were added to a blocklist from a file.
enum ImportNotice {
    static func text(imported: Int, rejected: Int) -> String {
        rejected == 0
            ? tr("Imported %lld entries.", count: imported)
            : tr("%@; skipped %@.", tr("Imported %lld entries", count: imported), tr("%lld invalid lines", count: rejected))
    }
}
