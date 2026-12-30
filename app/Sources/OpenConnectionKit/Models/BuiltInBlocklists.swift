import Foundation
import PolicyCore

/// A telemetry blocklist shipped with the app as a plain-text file (repository folder `blocklists/`, app bundle
/// `Resources/blocklists/`). Installed as a blocklist group, which applies in every profile unless a profile switches it off.
public struct BuiltInBlocklist: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let onByDefault: Bool
}

/// A well-known public list offered as a one-click subscription. Nothing is downloaded until the person subscribes.
public struct SuggestedSubscription: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let url: String
}

public enum BuiltInBlocklists {
    public static let catalogue: [BuiltInBlocklist] = [
        BuiltInBlocklist(
            id: "analytics", name: "Analytics SDKs", summary: "Product analytics and attribution services used by apps and websites.", onByDefault: true),
        BuiltInBlocklist(
            id: "crash-reporting", name: "Crash Reporting", summary: "Crash and error reporting services that send stack traces and device details.",
            onByDefault: true),
        BuiltInBlocklist(id: "microsoft", name: "Microsoft Telemetry", summary: "Office, Teams, Edge and Visual Studio Code telemetry.", onByDefault: true),
        BuiltInBlocklist(id: "google", name: "Google Telemetry", summary: "Google Analytics, Firebase logging and Crashlytics.", onByDefault: true),
        BuiltInBlocklist(id: "adobe", name: "Adobe Telemetry", summary: "Adobe analytics and Creative Cloud usage reporting.", onByDefault: true),
        BuiltInBlocklist(id: "apps", name: "Other App Telemetry", summary: "Mozilla, Unity and Slack telemetry endpoints.", onByDefault: true),
        BuiltInBlocklist(
            id: "apple", name: "Apple Analytics", summary: "Apple analytics and ad attribution. Off at first: some Apple features may expect these.",
            onByDefault: false)
    ]
    public static let suggestedSubscriptions: [SuggestedSubscription] = [
        SuggestedSubscription(
            id: "hagezi-apple", name: "HaGeZi Apple Native Tracker", summary: "Apple device telemetry, maintained by HaGeZi.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.apple-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-microsoft", name: "HaGeZi Windows/Office Native Tracker", summary: "Microsoft telemetry, maintained by HaGeZi.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.winoffice-onlydomains.txt"),
        SuggestedSubscription(
            id: "hagezi-amazon", name: "HaGeZi Amazon Native Tracker", summary: "Amazon device and app telemetry, maintained by HaGeZi.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/native.amazon-onlydomains.txt"),
        SuggestedSubscription(
            id: "peter-lowe", name: "Peter Lowe's Ad and Tracking List", summary: "A long-running list of ad and tracking sites.",
            url: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=nohtml&showintro=0&mimetype=plaintext")
    ]
    /// Where the shipped files live: the app bundle's `blocklists` folder, or `OPENCONNECTION_BLOCKLISTS_DIR` (development runs).
    public static var bundledDirectory: URL? {
        if let override = DevelopmentSwitches.current["OPENCONNECTION_BLOCKLISTS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return Bundle.main.resourceURL?.appendingPathComponent("blocklists", isDirectory: true)
    }
    public static func data(for item: BuiltInBlocklist, in directory: URL?) throws -> Data {
        guard let directory else {
            throw StoreError.invalid(tr("This copy of OpenConnection is missing its built-in blocklists. Install OpenConnection again."))
        }
        do { return try Data(contentsOf: directory.appendingPathComponent(item.id + ".txt")) } catch {
            throw StoreError.invalid(tr("Could not read the built-in list %@.txt.", item.id))
        }
    }
}

extension RuleRepository {
    /// The lists in the order the pages show them: the shipped ones as in the catalogue, then the others by name. The service puts a list
    /// that Undo brings back at the end of its own order, and here it returns to its place.
    var shownBlocklists: [RuleGroup] {
        let catalogue = BuiltInBlocklists.catalogue.map(\.id)
        func place(_ list: RuleGroup) -> Int? { groupMetadata[list.id]?.builtInID.flatMap { catalogue.firstIndex(of: $0) } }
        let shipped = blocklists.compactMap { list in place(list).map { (list: list, place: $0) } }.sorted { $0.place < $1.place }.map(\.list)
        return shipped + Self.byName(blocklists.filter { place($0) == nil }, id: \.id) { groupName($0.id) }
    }
    /// The rule groups and the profiles as the pages show them, by name, for the same reason.
    var shownRuleGroups: [RuleGroup] { Self.byName(ruleGroups, id: \.id) { groupName($0.id) } }
    var shownProfiles: [Profile] { Self.byName(profiles, id: \.id, name: \.name) }
    private static func byName<Item>(_ items: [Item], id: (Item) -> String, name: (Item) -> String) -> [Item] {
        items.map { (item: $0, name: name($0)) }.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? id(a.item) < id(b.item) : order == .orderedAscending
        }.map(\.item)
    }
    /// The list's name without the "Telemetry · " that sorts the shipped ones together elsewhere. The word is in the language the list was
    /// installed in, which need not be the one the app now speaks.
    func shortName(ofBlocklist id: String) -> String {
        let name = groupName(id)
        guard groupMetadata[id]?.builtInID != nil, let mark = name.range(of: " · ") else { return name }
        return String(name[mark.upperBound...])
    }
    /// The group installed from a shipped list, if any.
    public func builtInGroup(_ id: String) -> RuleGroup? {
        groups.first { $0.isBlocklist && groupMetadata[$0.id]?.builtInID == id }
    }
    /// Installs a shipped list as a blocklist group, or refreshes an installed one from its file (entries the file dropped go).
    /// A first install switches the group on or off as the list's default says; a refresh keeps the person's choice.
    @discardableResult public func installBuiltIn(_ item: BuiltInBlocklist, from directory: URL? = BuiltInBlocklists.bundledDirectory) throws -> RuleGroup {
        let data = try BuiltInBlocklists.data(for: item, in: directory)
        let existing = builtInGroup(item.id)
        let result = try importBlocklist(data, name: tr("Telemetry") + " · " + tr(item.name), into: existing?.id)
        updateGroupMetadata(result.group.id) {
            $0.kind = .builtIn
            $0.builtInID = item.id
            if $0.details.isEmpty { $0.details = tr(item.summary) }
        }
        if existing == nil && !item.onByDefault { try setGroupEnabled(false, groupID: result.group.id) }
        persist()
        return builtInGroup(item.id) ?? result.group
    }
    /// Installs every shipped list that is not installed yet. Returns how many were added.
    @discardableResult public func installMissingBuiltInBlocklists(from directory: URL? = BuiltInBlocklists.bundledDirectory) throws -> Int {
        var added = 0
        for item in BuiltInBlocklists.catalogue where builtInGroup(item.id) == nil {
            try installBuiltIn(item, from: directory)
            added += 1
        }
        return added
    }
    /// Switches a rule group or blocklist off (or back on) for one profile. It keeps applying in every other profile.
    public func setGroup(_ groupID: String, disabled: Bool, inProfile profileID: String) throws {
        try guardEditing()
        guard let i = groups.firstIndex(where: { $0.id == groupID }) else { throw StoreError.notFound }
        guard profiles.contains(where: { $0.id == profileID }) else { throw StoreError.notFound }
        var candidate = policy
        var list = Set(candidate.groups?[i].disabledInProfiles ?? [])
        if disabled { list.insert(profileID) } else { list.remove(profileID) }
        candidate.groups?[i].disabledInProfiles = list.isEmpty ? nil : list.sorted()
        try commit(candidate)
        emit([.upsertGroup(candidate.groups![i])])
    }
    /// Whether a group applies while `profileID` is active.
    public func group(_ groupID: String, appliesIn profileID: String?) -> Bool {
        guard let g = groups.first(where: { $0.id == groupID }), g.enabled else { return false }
        guard let profileID else { return true }
        return !(g.disabledInProfiles?.contains(profileID) ?? false)
    }
}
