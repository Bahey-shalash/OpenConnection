import Foundation
import PolicyCore

/// One rule as the rules list shows it.
public struct RuleRow: Identifiable, Sendable {
    public let rule: Rule
    public let meta: RuleMetadata
    public let active: Bool
    public let groupName: String?
    public let profileName: String?
    /// The time the row was built for: expiry texts are relative to it.
    public let now: Date
    /// It ran out and is kept only to look at: neither on nor off.
    public var expired = false
    public var id: String { rule.id }
    public var processName: String { RuleSummary.processName(rule.process) }
    public var summary: String { RuleSummary.describe(rule) }
    public var status: String {
        var parts: [String] = []
        if !meta.approved { parts.append(tr("New")) }
        if let l = RuleSummary.lifetimeText(rule.lifetime, now: now) { parts.append(l) }
        if (rule.priority ?? 0) > 0 { parts.append(tr("Priority")) }
        if meta.useCount > 0 { parts.append(tr("Used %lld×", meta.useCount)) }
        return parts.joined(separator: " · ")
    }
    /// What VoiceOver says of the row after its sentence: what the eye gets from the pale row, the symbols and the badges.
    func spokenFacts(owner: String, showGroup: Bool) -> [String] {
        var facts = [expired ? tr("Expired") : active ? tr("Active") : rule.enabled == false ? tr("Off") : tr("Inactive")]
        if !status.isEmpty { facts.append(contentsOf: status.components(separatedBy: " · ").filter { $0 != facts[0] }) }
        if rule.userID != nil { facts.append(tr("User") + ": " + owner) }
        if let profileName { facts.append(tr("Profile") + ": " + profileName) }
        if showGroup, let groupName { facts.append(tr("Group") + ": " + groupName) }
        if let notes = rule.shownNotes, !notes.isEmpty { facts.append(notes) }
        return facts
    }
    /// The server text of a rule ("doubleclick.net"), used by blocklist entries.
    public var endpoint: String {
        let d = rule.destination
        let values = d?.values ?? d?.value.map { [$0] } ?? []
        return values.isEmpty ? RuleSummary.destinationText(d) : values.joined(separator: ", ")
    }
    public var endpointSymbol: String {
        switch rule.destination?.kind {
        case .domain?: "globe"
        case .host?: "server.rack"
        case .ip?, .cidr?: "network"
        default: "asterisk"
        }
    }
}

/// A row with a flag that marks the first row of its process cluster (only the first row shows the process).
public struct RuleEntry: Identifiable, Sendable {
    public let row: RuleRow
    public let showProcess: Bool
    public var id: String { row.id }

    /// Lists sorted naturally cluster by process, except those the query already orders by date.
    public static func entries(_ list: [RuleRow], sort: RuleSort, item: RuleSidebarItem) -> [RuleEntry] {
        let cluster = sort == .natural && !item.isDateOrdered
        var previous: String?
        return list.map { row in
            defer { previous = row.processName }
            return RuleEntry(row: row, showProcess: !cluster || previous != row.processName)
        }
    }
}

/// Who a rule belongs to, as the filter popover offers it.
public enum RuleOwnerKind: CaseIterable, Hashable, Sendable {
    case me, anyone, system
    public var title: String {
        switch self {
        case .me: tr("Me")
        case .anyone: tr("Anyone")
        case .system: tr("System")
        }
    }
    public var symbol: String {
        switch self {
        case .me: "person"
        case .anyone: "person.2"
        case .system: "gearshape"
        }
    }
    public static func of(_ rule: Rule, currentUserID: UInt32) -> RuleOwnerKind {
        guard let id = rule.userID else { return .anyone }
        return id == 0 ? .system : (id == currentUserID ? .me : .anyone)
    }
}

/// What kind of program a rule names, as the filter popover offers it.
public enum RuleProcessKind: CaseIterable, Hashable, Sendable {
    case application, background, macOS
    public var title: String {
        switch self {
        case .application: tr("Application")
        case .background: tr("Runs in the background")
        case .macOS: tr("Part of macOS")
        }
    }
    public var symbol: String {
        switch self {
        case .application: "macwindow"
        case .background: "terminal"
        case .macOS: "apple.terminal"
        }
    }
    public static func of(_ rule: Rule) -> RuleProcessKind? {
        guard let path = KnownPrograms.shared.path(of: rule.process) else { return nil }
        if ["/System/", "/usr/", "/sbin/", "/bin/"].contains(where: path.hasPrefix) { return .macOS }
        return path.contains(".app") ? .application : .background
    }
}

/// Toolbar toggles and the "more filters" popover. Empty sets mean "no restriction".
public struct RuleFilter: Equatable, Sendable {
    public var verdicts = Set<Action>()
    public var directions = Set<Direction>()
    public var owners = Set<RuleOwnerKind>()
    public var processKinds = Set<RuleProcessKind>()
    public var servers = Set<DestinationKind>()
    public init() {}
    /// The decisions the filter offers in a list: what the capsules do not. "Blocked" has one, so All Rules offers only the other one.
    public static func verdictChoices(in item: RuleSidebarItem) -> [Action] {
        switch item {
        case .denied: []
        case .all: [.allow]
        default: [.allow, .deny]
        }
    }
    public var isActive: Bool { !(verdicts.isEmpty && directions.isEmpty && owners.isEmpty && processKinds.isEmpty && servers.isEmpty) }
    public func matches(_ r: Rule, currentUserID: UInt32) -> Bool {
        // A rule that only notifies, plays a sound or hides from the Map has no verdict.
        if !verdicts.isEmpty && (r.presentation != nil || !verdicts.contains(r.action)) { return false }
        if !directions.isEmpty, let d = r.direction, !directions.contains(d) { return false }
        if !owners.isEmpty && !owners.contains(RuleOwnerKind.of(r, currentUserID: currentUserID)) { return false }
        if !processKinds.isEmpty { guard let k = RuleProcessKind.of(r), processKinds.contains(k) else { return false } }
        if !servers.isEmpty {
            let kind = r.destination?.kind ?? .any
            if !servers.contains(kind) && !(kind == .cidr && servers.contains(.ip)) { return false }
        }
        return true
    }
}

/// How the rules list orders its rows. `natural` keeps the order of `RuleQuery`.
public enum RuleSort: String, CaseIterable, Identifiable, Sendable {
    case natural, modified, lastUsed, usage, action
    public var id: String { rawValue }
    public func title(dateOrdered: Bool) -> String {
        switch self {
        case .natural: dateOrdered ? tr("Date") : tr("App")
        case .modified: tr("Modification Date")
        case .lastUsed: tr("Last Used Date")
        case .usage: tr("Usage")
        case .action: tr("Action")
        }
    }
}

/// Which entries of a blocklist show.
public enum EntryFilter: String, CaseIterable, Identifiable, Sendable {
    case all, used, disabled, unapproved
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: tr("All")
        case .used: tr("Used")
        case .disabled: tr("Disabled")
        case .unapproved: tr("New")
        }
    }
}

/// The stages of the rules list after `RuleQuery`: the filter, the blocklist entry filter and the sort.
public struct RuleListQuery: Equatable, Sendable {
    public var filter = RuleFilter()
    public var sort: RuleSort
    public var entryFilter: EntryFilter = .all

    /// Blocklists start with the most recently used entries, other lists in the query's order.
    public init(item: RuleSidebarItem) { sort = item.isBlocklist ? .lastUsed : .natural }

    /// The filter stage. Blocklists have no filter button, so it does not apply to them.
    public func filtered(_ rules: [Rule], item: RuleSidebarItem, currentUserID: UInt32) -> [Rule] {
        !item.isBlocklist && filter.isActive ? rules.filter { filter.matches($0, currentUserID: currentUserID) } : rules
    }
    /// The entry filter stage, for blocklists, and the sort.
    public func arranged(_ rows: [RuleRow], item: RuleSidebarItem) -> [RuleRow] {
        var out = rows
        if item.isBlocklist {
            switch entryFilter {
            case .all: break
            case .used: out = out.filter { $0.meta.useCount > 0 }
            case .disabled: out = out.filter { $0.rule.enabled == false }
            case .unapproved: out = out.filter { !$0.meta.approved }
            }
        }
        switch sort {
        case .natural: break
        case .modified: out.sort { $0.meta.modifiedAt > $1.meta.modifiedAt }
        case .lastUsed: out.sort { ($0.meta.lastUsedAt ?? .distantPast) > ($1.meta.lastUsedAt ?? .distantPast) }
        case .usage: out.sort { $0.meta.useCount > $1.meta.useCount }
        case .action: out.sort { $0.rule.action.rawValue < $1.rule.action.rawValue }
        }
        return out
    }
}

/// Picks the rule that "Approve and Select Next" moves to.
public enum RuleReviewQueue {
    /// The first unapproved id of the visible list, `current` excluded. nil when none is left.
    public static func next(after current: String, in visible: [String], isUnapproved: (String) -> Bool) -> String? {
        visible.first { $0 != current && isUnapproved($0) }
    }
}
