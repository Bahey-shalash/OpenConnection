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
        case .unapproved:
            tr(
                """
                Rules made because nobody answered a question wait here until you approve them. In Settings under Advanced you can let other \
                new rules wait here too.
                """)
        case .temporary: tr("Set a time limit in a rule or when you answer a question to make one.")
        case .group, .profile: tr("Add one here, or drag rules onto its name in All Rules.")
        case .blocklist: tr("Import a file with one site per line.")
        default: ""
        }
    }
    /// The count under a list's title: rules, or entries for a blocklist.
    public func countText(_ count: Int) -> String {
        if isBlocklist { return count == 1 ? tr("1 entry") : "\(count.formatted()) " + tr("entries") }
        return count == 0 ? tr("No rules") : count == 1 ? tr("1 rule") : "\(count.formatted()) " + tr("rules")
    }
}

/// What the Rules screen asks of the rules: the rows of a list and the composed actions (an edit, then whatever follows it). It also keeps
/// what the person typed, chose and half finished, so that it is all there when they come back to the page.
@MainActor @Observable public final class RulesScreenModel {
    let repository: RuleRepository
    private let settings: SettingsStore
    private let currentUserID: UInt32

    /// What was typed into the forms for something new and not made yet.
    let newRuleDraft = FormDraft<RuleDraft>()
    let newProfileDraft = FormDraft<NewProfileForm>()
    let newGroupDraft = FormDraft<NewGroupForm>()

    /// One search for every list: looking in another one keeps it.
    public var search = ""
    public var changeKind: RecentChangeKind = .all
    public var unusedPeriod: UnusedPeriod = .month
    /// The column is there from the start, so that a first click does not move the row away from under the pointer.
    public var showsInspector = true
    /// The column the entries of a blocklist are shown by, as the person left it.
    var blocklistOrder = BlocklistOrder()
    /// The row the list should scroll to. The list takes it and clears it.
    public var scrollTarget: String?
    /// Counts up each time the editor is asked for, so that it takes the keyboard.
    public private(set) var editorRequests = 0
    /// Asked for, and no editor has taken the keyboard yet: with the column hidden it does not exist when it is asked for.
    private var wantsEditor = false
    private var queries: [String: RuleListQuery] = [:]
    private var selections: [String: Set<String>] = [:]
    /// Rules that are half edited, by ID.
    private var edits: [String: Edit] = [:]
    /// Suggested rules taken into use a moment ago. They stay a little, saying so, before they leave.
    private var used: [(index: Int, rule: Rule)] = []
    /// How long such a row stays.
    static let shows: TimeInterval = 1.2

    /// Counts up when a program that a rule names by its signature was found, so that the list shows its name.
    private(set) var programsFound = 0
    /// Programs that were online, the last ones first.
    @ObservationIgnored var seenPrograms: () async -> [String] = { [] }
    @ObservationIgnored var readSignature: (String) async -> CodeSignatureInfo? = { await CodeSignatureInfo.load(path: $0) }

    public init(repository: RuleRepository, settings: SettingsStore, currentUserID: UInt32) {
        self.repository = repository
        self.settings = settings
        self.currentUserID = currentUserID
    }

    // MARK: the list

    /// The list: `RuleQuery`, then the filter, the rows, the entry filter and the sort.
    public func rows(item: RuleSidebarItem, search: String, changeKind: RecentChangeKind, unusedPeriod: UnusedPeriod, query: RuleListQuery) -> [RuleRow] {
        _ = programsFound
        let rules = RuleQuery.rules(in: repository, item: item, search: search, changeKind: changeKind, unusedPeriod: unusedPeriod)
        let rows = query.filtered(rules, item: item, currentUserID: currentUserID).map { row($0, expired: item == .suggestion(.expiredTemporary)) }
        return query.arranged(rows, item: item)
    }
    /// Finds the programs that rules name only by their signature, so that the list can say "Chrome" and not "com.google.Chrome".
    func findPrograms() async {
        let patterns = repository.rules.individual.compactMap(\.process)
        if await KnownPrograms.shared.find(patterns, among: await seenPrograms(), read: readSignature) { programsFound += 1 }
    }
    /// The list as the person left it: their search, filter and sort.
    public func list(_ item: RuleSidebarItem) -> [RuleRow] {
        rows(item: item, search: search, changeKind: changeKind, unusedPeriod: unusedPeriod, query: query(item))
    }
    public func query(_ item: RuleSidebarItem) -> RuleListQuery { queries[item.id] ?? RuleListQuery(item: item) }
    public func setQuery(_ query: RuleListQuery, for item: RuleSidebarItem) { queries[item.id] = query }
    /// Whether something the person chose hides rules of the list.
    public func isNarrowed(_ item: RuleSidebarItem) -> Bool {
        !search.isEmpty || (!item.isBlocklist && query(item).filter.isActive) || (item.isBlocklist && query(item).entryFilter != .all)
            || (item == .recentChanges && changeKind != .all)
    }
    /// What Recent Changes says while its picker hides every change there is; nothing when there is none to hide.
    public func hiddenChangesTitle(_ item: RuleSidebarItem) -> String? {
        guard item == .recentChanges, changeKind != .all, !RuleQuery.rules(in: repository, item: item).isEmpty else { return nil }
        return changeKind == .added ? tr("No rule was added this week") : tr("No rule was modified this week")
    }
    private func row(_ r: Rule, expired: Bool) -> RuleRow {
        RuleRow(
            rule: r, meta: repository.metadata(for: r.id), active: repository.isActive(r), groupName: r.groupID.map(repository.groupName),
            profileName: r.profileID.flatMap { id in repository.profiles.first { $0.id == id }?.name }, now: repository.now, expired: expired)
    }
    /// What the window calls a list.
    public func title(_ item: RuleSidebarItem) -> String {
        switch item {
        case .group(let id), .blocklist(let id): repository.groupName(id)
        case .profile(let id): id.flatMap { id in repository.profiles.first { $0.id == id }?.name } ?? tr("Effective in all profiles")
        default: item.title
        }
    }
    /// The date text on a row of a list ordered by date.
    public func dateText(_ row: RuleRow, item: RuleSidebarItem) -> String? {
        item.listedDate(of: row.meta).map { $0.formatted(.relative(presentation: .named)) }
    }

    // MARK: selection

    /// The rows an action on the list applies to: the selection, or the whole list without one.
    public static func targets(selection: Set<String>, list: [RuleRow]) -> [String] { selection.isEmpty ? list.map(\.id) : Array(selection) }
    public func select(_ ids: Set<String>, in item: RuleSidebarItem) {
        // Another selection is another editor: a request for the last one is over.
        if ids != selections[item.id] { wantsEditor = false }
        selections[item.id] = ids
    }
    /// What is selected in a list. What a search or a filter hides does not count, so nothing is done to rules that are not seen, and what
    /// no longer exists does not either.
    public func selection(_ item: RuleSidebarItem, list: [RuleRow]) -> Set<String> { selection(item) { $0.intersection(list.lazy.map(\.id)) } }
    /// The same over lazy rows, which makes none of them.
    func selection(_ item: RuleSidebarItem, rows: RuleRows) -> Set<String> { selection(item, shown: rows.listed) }
    private func selection(_ item: RuleSidebarItem, shown: (Set<String>) -> Set<String>) -> Set<String> {
        guard let ids = selections[item.id], !ids.isEmpty else { return [] }
        let listed = shown(ids)
        if isNarrowed(item) || listed.count == ids.count || ids.count > 1 { return listed }
        // The one rule in the editor stays there when it leaves the list, say by being approved. Of several, nothing is done to unseen ones.
        // A rule that ran out is among the expired ones now: in the list it was in nothing could be done to it.
        let there = item == .suggestion(.expiredTemporary) ? repository.expiredTemporary : repository.rules.rules(withIDs: ids)
        return ids.intersection(there.map(\.id))
    }
    public func hasUnapproved(_ ids: Set<String>) -> Bool { ids.contains { !repository.metadata(for: $0).approved } }
    /// Whether one of them ends by itself: only such a rule can be made permanent.
    func hasTemporary(_ ids: Set<String>) -> Bool { repository.rules.rules(withIDs: ids).contains { ($0.lifetime?.kind ?? .forever) != .forever } }
    /// Selecting rules approves them when the Advanced setting asks for it.
    public func selectionChanged(_ ids: Set<String>) {
        if settings.settings.advanced.approveRulesAutomatically { repository.approve(ruleIDs: ids.filter { !repository.metadata(for: $0).approved }) }
    }
    /// Approves the selected rules and returns the selection to move to, through the rows the user sees: the toolbar filter and the sort
    /// apply (BUG-CFG-04). nil with nothing selected.
    public func approveAndNext(selection: Set<String>, visible: [RuleRow]) -> Set<String>? {
        guard let current = selection.first else { return nil }
        repository.approve(ruleIDs: Array(selection))
        let next = RuleReviewQueue.next(after: current, in: visible.map(\.id)) { !repository.metadata(for: $0).approved }
        return next.map { [$0] } ?? []
    }

    /// Where a rule that was made or changed can be seen.
    public enum Revealed: Equatable, Sendable {
        /// In this list.
        case shown
        /// In this list, after the search and the filters that hid it were cleared.
        case cleared
        /// Not in this list at all.
        case elsewhere
    }
    /// Selects a rule and asks the list to scroll to it, clearing what hides it.
    public func reveal(_ id: String, in item: RuleSidebarItem) -> Revealed {
        let id = repository.rules.isSecond(id) ? RulePair.first(of: id) : id
        var result = Revealed.shown
        if !ruleRows(item).ids.contains(id) {
            let (oldSearch, oldQuery, oldKind) = (search, queries[item.id], changeKind)
            search = ""
            changeKind = .all
            var query = query(item)
            query.filter = RuleFilter()
            query.entryFilter = .all
            queries[item.id] = query
            guard ruleRows(item).ids.contains(id) else {
                (search, queries[item.id], changeKind) = (oldSearch, oldQuery, oldKind)
                return .elsewhere
            }
            result = .cleared
        }
        selections[item.id] = [id]
        scrollTarget = id
        return result
    }

    /// The row to select when these go: the one after the last of them, or else the one before the first.
    public static func neighbour(of removed: Set<String>, in ids: [String]) -> String? {
        guard let last = ids.lastIndex(where: removed.contains), let first = ids.firstIndex(where: removed.contains) else { return nil }
        return ids[(last + 1)...].first { !removed.contains($0) } ?? ids[..<first].last { !removed.contains($0) }
    }

    /// What is dragged when a row is picked up: every selected rule when the row is one of them.
    public func carried(_ row: RuleRow, selection: Set<String>, list: [RuleRow]) -> Carried {
        let rows = selection.contains(row.id) ? list.filter { selection.contains($0.id) } : [row]
        let ids = rows.map(\.id)
        return .rules(ids, text: carriedText(Set(ids), list: rows))
    }

    /// What Command-C puts on the clipboard. Nothing without a selection, so that the clipboard stays as it is.
    public func copied(_ selection: Set<String>, list: [RuleRow]) -> String? {
        selection.isEmpty ? nil : carriedText(selection, list: list)
    }

    /// The selected rules in words, for copying.
    public func carriedText(_ selection: Set<String>, list: [RuleRow]) -> String {
        list.filter { selection.contains($0.id) }.map { $0.processName + ": " + $0.summary }.joined(separator: "\n")
    }

    // MARK: half-edited rules

    struct Edit {
        /// The rule as it was when the person last typed, to tell their changes from others.
        var original: RuleDraft
        var draft: RuleDraft
    }
    /// The editor's content for a rule: what the person typed, on top of the rule as it is now.
    public func draft(for rule: Rule) -> RuleDraft {
        let now = RuleDraft(rule: rule, now: repository.now)
        guard let edit = edits[rule.id] else { return now }
        return edit.draft.rebased(from: edit.original, onto: now)
    }
    public func keep(_ draft: RuleDraft, for rule: Rule) {
        let now = RuleDraft(rule: rule, now: repository.now)
        edits[rule.id] = draft.differs(from: now) ? Edit(original: now, draft: draft) : nil
    }
    public func hasDraft(_ id: String) -> Bool {
        guard edits[id] != nil, let rule = repository.rule(id) else { return false }
        return draft(for: rule).differs(from: RuleDraft(rule: rule, now: repository.now))
    }
    /// Something was typed into an editor and not saved.
    var hasDrafts: Bool { edits.keys.contains(where: hasDraft) }
    public func discardDraft(_ id: String) { edits[id] = nil }
    /// Saves what the editor holds, as a new rule or over the one it came from.
    public func save(_ draft: RuleDraft, isNew: Bool) throws {
        let rule = try draft.makeRule()
        if isNew { try repository.add(rule) } else { try repository.update(rule) }
        edits[rule.id] = nil
    }
    public func openEditor() {
        showsInspector = true
        editorRequests += 1
        wantsEditor = true
    }
    /// Whether the editor was asked for. It asks once, when it appears or while it is there.
    public func takeEditorRequest() -> Bool {
        defer { wantsEditor = false }
        return wantsEditor
    }

    // MARK: actions

    public func setEnabled(_ on: Bool, rule id: String) throws {
        try repository.setEnabled(on, ruleIDs: [id])
    }
    public func setEnabled(_ on: Bool, rules ids: [String]) throws {
        try repository.setEnabled(on, ruleIDs: ids)
    }
    public func delete(_ ids: [String]) throws {
        try repository.delete(ruleIDs: ids)
    }
    /// Removes rows from a list and selects their neighbour. An expired rule is not a rule any more, so it is dismissed.
    public func remove(_ ids: Set<String>, from item: RuleSidebarItem) throws {
        let rows = ruleRows(item)
        let shown = item.isBlocklist ? SortedEntries().rows(rows, by: blocklistOrder) : rows
        let next = Self.neighbour(of: ids, in: Array(shown.ids))
        if item == .suggestion(.expiredTemporary) {
            try repository.guardService()
            for id in ids { repository.dismissExpired(id) }
        } else {
            try delete(Array(ids))
        }
        selections[item.id] = next.map { [$0] } ?? []
    }
    public func makeExpiredPermanent(_ ids: [String]) throws {
        for id in ids { try repository.makeExpiredPermanent(id) }
    }
    public func makeSuggestedPermanent(_ ids: [String]) throws {
        try repository.makePermanent(ruleIDs: ids)
    }
    /// Moves rules into a group, or out of every group.
    @discardableResult public func move(_ ids: [String], toGroup group: String?) throws -> Int {
        try change(ids) { $0.groupID = group }
    }
    /// Makes rules apply in one profile, or in every profile.
    @discardableResult public func add(_ ids: [String], toProfile profile: String?) throws -> Int {
        try change(ids) { $0.profileID = profile }
    }
    /// Returns how many rules it changed.
    private func change(_ ids: [String], _ edit: (inout Rule) -> Void) throws -> Int {
        var changed = 0
        let blocklists = Set(repository.blocklists.map(\.id))
        for id in ids {
            // An entry of a blocklist belongs to its list.
            guard var rule = repository.rule(id), !(rule.groupID.map(blocklists.contains) ?? false) else { continue }
            let old = rule
            edit(&rule)
            guard rule != old else { continue }
            try repository.update(rule)
            changed += 1
        }
        return changed
    }
    /// Puts the rules of a file into a group, or into a new one with the file's name. `told` gets what came of it.
    public func importRules(
        _ rules: [Rule], into group: String?, named name: String, strategy: RuleImportStrategy, told: (RuleRepository.ImportedRules) -> Void = { _ in }
    ) throws -> String {
        let target = try group ?? repository.addGroup(name: name).id
        do { told(try repository.importRules(rules, intoGroup: target, strategy: strategy)) } catch {
            // Rules that are refused leave no empty group behind, whose name would then be taken.
            if group == nil { try repository.deleteGroup(target, deleteRules: true) }
            throw error
        }
        return target
    }
    // MARK: names

    /// Why a group or a list cannot be called this, while it is typed. Nothing for an empty field: the button is off then.
    public func groupNameProblem(_ name: String, of id: String? = nil) -> String? {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = repository.groupMetadata.contains { $0.key != id && $0.value.name.caseInsensitiveCompare(typed) == .orderedSame }
        return taken ? tr("A group named %@ already exists.", typed) : nil
    }
    public func profileNameProblem(_ name: String, of id: String? = nil) -> String? {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = repository.profiles.contains { $0.id != id && $0.name.caseInsensitiveCompare(typed) == .orderedSame }
        return taken ? ProfileError.duplicateName.description : nil
    }

    // MARK: suggested rules

    /// The waiting suggestions, with those just taken into use still in their places.
    public var suggestions: [Rule] {
        var out = repository.proposals
        for entry in used.sorted(by: { $0.index < $1.index }) where !out.contains(where: { $0.id == entry.rule.id }) {
            out.insert(entry.rule, at: min(entry.index, out.count))
        }
        return out
    }
    public func wasUsed(_ id: String) -> Bool { used.contains { $0.rule.id == id } && !repository.proposals.contains { $0.id == id } }
    public func use(suggestion rule: Rule) throws {
        let index = suggestions.firstIndex { $0.id == rule.id } ?? 0
        try repository.approveProposal(rule.id)
        used.append((index, rule))
        Task { [weak self, clock = repository.clock] in
            try? await clock.sleep(for: Self.shows)
            self?.used.removeAll { $0.rule.id == rule.id }
        }
    }
}

/// What the notice says after entries were added to a blocklist from a file.
enum ImportNotice {
    static func text(imported: Int, rejected: Int) -> String {
        rejected == 0
            ? tr("Imported %lld entries.", count: imported)
            : tr("%@; skipped %@.", tr("Imported %lld entries", count: imported), tr("%lld invalid lines", count: rejected))
    }
    /// The same for entries that joined the ones the list has.
    static func added(_ new: Int, rejected: Int) -> String {
        rejected == 0 ? tr("%lld sites added.", count: new) : text(imported: new, rejected: rejected)
    }
}
