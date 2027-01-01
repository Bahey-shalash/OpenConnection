import Foundation
import PolicyCore

public enum RuleSidebarItem: Codable, Hashable, Identifiable, Sendable {
    case all, active, recentlyUsed, recentChanges, unapproved, temporary, denied
    /// Suggested by programs. They are off, and no other list shows them.
    case proposed
    case group(String), blocklist(String), profile(String?)
    case maintenance(MaintenanceKind), suggestion(SuggestionKind)
    public var id: String {
        switch self {
        case .all: "all"
        case .active: "active"
        case .recentlyUsed: "recentlyUsed"
        case .recentChanges: "recentChanges"
        case .unapproved: "unapproved"
        case .temporary: "temporary"
        case .denied: "denied"
        case .proposed: "proposed"
        case .group(let g): "group:\(g)"
        case .blocklist(let b): "blocklist:\(b)"
        case .profile(let p): "profile:\(p ?? "none")"
        case .maintenance(let m): "maintenance:\(m.rawValue)"
        case .suggestion(let k): "suggestion:\(k.rawValue)"
        }
    }
    public var title: String {
        switch self {
        case .all: tr("All Rules")
        case .active: tr("Active")
        case .recentlyUsed: tr("Recently Used")
        case .recentChanges: tr("Recent Changes")
        case .unapproved: tr("New")
        case .temporary: tr("Temporary")
        case .denied: tr("Blocked")
        case .proposed: tr("Suggested")
        case .group: tr("Rule Group")
        case .blocklist: tr("Blocklist")
        case .profile: tr("Profile")
        case .maintenance(let m): m.title
        case .suggestion(let k): k.title
        }
    }
    public var symbol: String {
        switch self {
        case .all: "list.bullet"
        case .active: "checkmark.square"
        case .recentlyUsed: "clock.badge.checkmark"
        case .recentChanges: "clock.arrow.circlepath"
        case .unapproved: "circle.dotted"
        case .temporary: "hourglass"
        case .denied: "xmark.square"
        case .proposed: "lightbulb"
        case .group: "folder"
        case .blocklist: "hand.raised"
        case .profile: "person.crop.square"
        case .maintenance(let m): m.symbol
        case .suggestion(let k): k.symbol
        }
    }
    public var explanation: String {
        switch self {
        case .all: tr("Every rule except blocklist entries.")
        case .active: tr("Rules that are enabled, whose group and profile are active, while the network filter is on.")
        case .recentlyUsed: tr("Rules that decided a connection in the last 7 days, newest first.")
        case .recentChanges: tr("Rules added or modified in the last 7 days.")
        case .unapproved: tr("New rules waiting for your review. Approve them once you have checked them.")
        case .temporary: tr("Rules that end after a time, a quit, a logout or a restart.")
        case .denied: tr("Rules that block connections.")
        case .proposed: tr("Rules that programs suggested. They are off until you use them.")
        case .group: tr("Rules in this group.")
        case .blocklist: tr("Entries of this blocklist. All entries block.")
        case .profile: tr("Rules that apply only while this profile is active.")
        case .maintenance(let m): m.explanation
        case .suggestion(let k): k.explanation
        }
    }
}

extension RuleSidebarItem {
    /// The views with their own capsule over the list. Every other one is in the "More" menu beside them.
    public static let everyday: [RuleSidebarItem] = [.all, .denied, .temporary, .unapproved]
    public static let furtherViews: [RuleSidebarItem] = [.active, .recentlyUsed, .recentChanges]
}

public enum MaintenanceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case invalid, noIdentityCheck, redundant, unused
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .invalid: tr("Invalid Rules")
        case .noIdentityCheck: tr("No Identity Check")
        case .redundant: tr("Redundant Rules")
        case .unused: tr("Unused Rules")
        }
    }
    public var symbol: String {
        switch self {
        case .invalid: "exclamationmark.triangle"
        case .noIdentityCheck: "person.fill.questionmark"
        case .redundant: "square.on.square"
        case .unused: "moon.zzz"
        }
    }
    public var explanation: String {
        switch self {
        case .invalid: tr("Rules for an app that is no longer where it was.")
        case .noIdentityCheck: tr("Rules that know an app only by its location, so a replaced copy would go unnoticed.")
        case .redundant: tr("Rules identical to another rule, so one of them does nothing.")
        case .unused: tr("Rules that have not decided any connection in the chosen period.")
        }
    }
}
public enum SuggestionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case alertTimeout, expiredTemporary
    public var id: String { rawValue }
    public var title: String { self == .alertTimeout ? tr("Answered by the Countdown") : tr("Expired Temporary Rules") }
    public var symbol: String { self == .alertTimeout ? "timer" : "hourglass.bottomhalf.filled" }
    public var explanation: String {
        self == .alertTimeout
            ? tr("Rules made when nobody answered a question in time. Keep them or remove them.")
            : tr("Temporary rules that ran out. Make one permanent if you still want it.")
    }
}

/// How long a rule must have gone unused to count as unused.
public enum UnusedPeriod: Double, CaseIterable, Identifiable, Sendable {
    case week = 604_800, threeWeeks = 1_814_400, month = 2_592_000, threeMonths = 7_776_000, sixMonths = 15_552_000, year = 31_536_000
    public var id: Double { rawValue }
    public var title: String {
        switch self {
        case .week: tr("1 week")
        case .threeWeeks: tr("3 weeks")
        case .month: tr("1 month")
        case .threeMonths: tr("3 months")
        case .sixMonths: tr("6 months")
        case .year: tr("1 year")
        }
    }
}

public enum RecentChangeKind: String, CaseIterable, Identifiable, Sendable {
    case all, added, modified
    public var id: String { rawValue }
}

@MainActor public enum RuleQuery {
    public static let recentWindow: TimeInterval = 7 * 86_400

    public static func rules(
        in store: RuleRepository, item: RuleSidebarItem, search: String = "", changeKind: RecentChangeKind = .all, unusedPeriod: UnusedPeriod = .week,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [Rule] {
        let seconds = store.rules.secondIDs
        let ordinary: [Rule] = store.ordinaryRules.filter { !$0.isWaitingProposal && !seconds.contains($0.id) }
        let now = store.now
        var result: [Rule]
        switch item {
        case .all: result = ordinary
        case .active: result = ordinary.filter(store.isActive)
        case .recentlyUsed:
            result = ordinary.filter { (store.metadata(for: $0.id).lastUsedAt.map { now.timeIntervalSince($0) <= recentWindow }) ?? false }
                .sorted { (store.metadata(for: $0.id).lastUsedAt ?? .distantPast) > (store.metadata(for: $1.id).lastUsedAt ?? .distantPast) }
        case .recentChanges:
            result = ordinary.filter { r in
                let m = store.metadata(for: r.id)
                guard now.timeIntervalSince(m.modifiedAt) <= recentWindow else { return false }
                let added = m.createdAt == m.modifiedAt
                switch changeKind {
                case .all: return true
                case .added: return added
                case .modified: return !added
                }
            }.sorted { store.metadata(for: $0.id).modifiedAt > store.metadata(for: $1.id).modifiedAt }
        case .unapproved: result = ordinary.filter { !store.metadata(for: $0.id).approved }
        case .temporary: result = ordinary.filter { $0.lifetime?.isTemporary == true }
        case .denied: result = ordinary.filter { $0.action == .deny }
        case .proposed: result = store.proposals
        case .group(let id): result = store.rules(inGroup: id).filter { !seconds.contains($0.id) }
        case .blocklist(let id): result = Array(store.rules(inGroup: id))
        case .profile(let id): result = ordinary.filter { $0.profileID == id }
        case .maintenance(let kind): result = maintenance(kind, ordinary: ordinary, store: store, unusedPeriod: unusedPeriod, fileExists: fileExists)
        case .suggestion(let kind):
            result =
                kind == .alertTimeout
                ? ordinary.filter { $0.notes?.contains(RuleRepository.alertTimeoutMarker) == true } : RuleList(store.expiredTemporary).firsts
        }
        let query = needle(search)
        if !query.isEmpty { result = result.filter { matches($0, query, groupName: store.groupName) } }
        switch item {
        case .recentlyUsed, .recentChanges: return result
        default:
            // Without a program every rule has the same name, as the entries of a blocklist do, and there is nothing to sort.
            guard result.contains(where: { $0.process != nil }) else { return result }
            return result.sorted {
                RuleSummary.processName($0.process).localizedCaseInsensitiveCompare(RuleSummary.processName($1.process)) == .orderedAscending
            }
        }
    }

    private static func needle(_ search: String) -> String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func matches(_ rule: Rule, _ query: String, groupName: (String) -> String) -> Bool {
        // The sentence names only the first few of several sites.
        let sites = rule.destination.map { $0.values ?? [$0.value ?? ""] } ?? []
        return
            ([RuleSummary.processName(rule.process), RuleSummary.describe(rule), rule.shownNotes ?? "", rule.process?.path ?? "", groupName(rule.groupID ?? "")]
            + sites)
            .contains { $0.lowercased().contains(query) }
    }

    /// Where in one group's rules the search finds something. A packed entry is read as it stands: its rule is not made, and its sentence is
    /// put together from one made once for its kind.
    static func places(in rules: RuleList, search: String, groupName: (String) -> String) -> [Int] {
        let query = needle(search)
        guard !query.isEmpty else { return Array(rules.indices) }
        var sentences: [DestinationKind: [String]] = [:]
        var names: [String: Bool] = [:]
        let anyProgram = RuleSummary.processName(nil).lowercased().contains(query)
        return rules.indices.filter { place in
            guard let entry = rules.packedEntry(at: place) else { return matches(rules[place], query, groupName: groupName) }
            let inName = names[entry.groupID] ?? groupName(entry.groupID).lowercased().contains(query)
            names[entry.groupID] = inName
            if anyProgram || inName || entry.value.lowercased().contains(query) { return true }
            // A sign no rule holds stands where the value goes.
            let parts =
                sentences[entry.kind]
                ?? RuleSummary.describe(Rule(id: "", action: .deny, destination: Destination(entry.kind, "\u{1}"))).components(separatedBy: "\u{1}")
            sentences[entry.kind] = parts
            return parts.joined(separator: entry.value).lowercased().contains(query)
        }
    }

    /// Rules of one maintenance view. `fileExists` is injected so tests need no files.
    static func maintenance(_ kind: MaintenanceKind, ordinary: [Rule], store: RuleRepository, unusedPeriod: UnusedPeriod, fileExists: (String) -> Bool)
        -> [Rule]
    {
        switch kind {
        case .invalid:
            return ordinary.filter { r in
                [r.process?.path, r.helper?.path].compactMap { $0 }.contains { $0.hasPrefix("/") && !fileExists($0) }
            }
        case .noIdentityCheck:
            return ordinary.filter { r in
                guard let p = r.process, p.path != nil else { return false }
                return p.codeIdentifier == nil && p.teamIdentifier == nil && p.requireTrustedSignature != true
            }
        case .redundant:
            // Of identical rules, keep the oldest of those in force in the most places. Every other copy is listed when removing it changes
            // no enforcement: one that holds in a profile where no kept copy does stays.
            let sorted = ordinary.sorted(by: { store.metadata(for: $0.id).createdAt < store.metadata(for: $1.id).createdAt })
            let keys = sorted.map(equivalenceKey)
            let reaches = places(where: sorted, in: store)
            var kept: [String: Set<String?>] = [:]
            var listed: Set<Int> = []
            for i in sorted.indices.sorted(by: { (reaches[$0].count, $1) > (reaches[$1].count, $0) }) {
                if let held = kept[keys[i]], reaches[i].isSubset(of: held) { listed.insert(i) } else { kept[keys[i], default: []].formUnion(reaches[i]) }
            }
            return sorted.indices.filter(listed.contains).map { sorted[$0] }
        case .unused:
            let cutoff = store.now.addingTimeInterval(-unusedPeriod.rawValue)
            return ordinary.filter { r in
                let m = store.metadata(for: r.id)
                if let used = m.lastUsedAt { return used < cutoff }
                return m.createdAt < cutoff
            }
        }
    }
    /// The profiles each rule holds in, nil standing for none: what its switch, its profile and its group leave of them.
    @MainActor private static func places(where rules: [Rule], in store: RuleRepository) -> [Set<String?>] {
        let all: [String?] = [nil] + store.profiles.map(\.id)
        let groups = Dictionary((store.policy.groups ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rules.map { rule in
            let group = rule.groupID.flatMap { groups[$0] }
            guard rule.enabled != false, group?.enabled != false else { return [] }
            let off = Set(group?.disabledInProfiles ?? [])
            return Set(all.filter { (rule.profileID == nil || rule.profileID == $0) && !($0.map(off.contains) ?? false) })
        }
    }
    /// Canonical form of a rule without its identity, enabled state and group, for finding duplicates.
    static func equivalenceKey(_ rule: Rule) -> String {
        var r = rule
        r.id = ""
        r.enabled = nil
        r.groupID = nil
        r.notes = nil
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(r)).flatMap { String(data: $0, encoding: .utf8) } ?? rule.id
    }

    /// How many rules a view shows while `search` is typed.
    public static func count(
        in store: RuleRepository, item: RuleSidebarItem, search: String = "", fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Int {
        rules(in: store, item: item, search: search, fileExists: fileExists).count
    }
}
