import Foundation
import AppKit
import PolicyCore

/// Whether the rules in force today let a program reach a server, for the Destinations list. It is worked out with the
/// policy engine on a made-up flow for the recorded program, server and port, so it follows the same precedence as live
/// traffic. Rules that name a program by signature are matched when the caller passes the signature of the recorded path.
public struct DestinationStatus: Equatable, Sendable {
    public enum Kind: String, Sendable { case blocked, allowed, unknown }
    public var kind: Kind
    /// Name of the blocklist that decided, when one did.
    public var blocklistName: String?
    /// The deciding rule (for a blocklist, the entry's rule).
    public var ruleID: String?
    /// One line for a tooltip or the detail panel, already localised.
    public var detail: String
    public static let unknown = DestinationStatus(kind: .unknown, blocklistName: nil, ruleID: nil, detail: tr("No rule covers this place yet"))
    public var title: String {
        switch kind {
        case .blocked: tr("Blocked")
        case .allowed: tr("Allowed")
        case .unknown: tr("No rule")
        }
    }

    /// One policy engine for all records. Safe off the main actor: it only reads the values passed in.
    nonisolated public static func evaluate(
        _ records: [DestinationRecord], configuration: Configuration, profileID: String?, groupNames: [String: String],
        subjects: [String: AppSubject] = [:], at now: Date
    )
        -> [String: DestinationStatus]
    {
        let unknowns = Dictionary(records.map { ($0.key, DestinationStatus.unknown) }, uniquingKeysWith: { a, _ in a })
        guard let policy = try? configuration.policy(forProfile: profileID), var engine = try? PolicyEngine(policy: policy) else { return unknowns }
        let rules = Dictionary(policy.rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var result: [String: DestinationStatus] = [:]
        for record in records {
            let address = record.addresses.first ?? (IPAddressSyntax.isValid(record.destination) ? record.destination : "0.0.0.0")
            let named = !IPAddressSyntax.isValid(record.destination)
            let flow = Flow(
                id: "destination-" + record.key, process: (subjects[record.processPath] ?? AppSubject(path: record.processPath)).process, userID: getuid(),
                direction: .outgoing, transport: .tcp,
                remoteAddress: address, remotePort: record.ports.first ?? 443, verifiedHostnames: named ? [record.destination] : nil, profileID: profileID,
                timestamp: now)
            let d = engine.evaluate(flow)
            let decided = d.selectionStatus != .operationMode && d.selectionStatus != .filterDisabled && d.selectionStatus != .unresolved
            guard decided, d.action != .ask else {
                result[record.key] = .unknown
                continue
            }
            var status = DestinationStatus(kind: d.action == .deny ? .blocked : .allowed, blocklistName: nil, ruleID: d.ruleID, detail: "")
            if let hit = d.blocklistHit, d.action == .deny {
                status.blocklistName = hit.groupID.flatMap { groupNames[$0] }
                status.detail = tr("Blocklist: %@", status.blocklistName ?? hit.entry ?? "")
            } else if let id = d.ruleID, let rule = rules[id] {
                status.detail = tr("Rule: %@", RuleSummary.describe(rule))
            } else {
                status.detail = tr("Rule")
            }
            result[record.key] = status
        }
        return result
    }
}

extension RuleRepository {
    /// Name of the list that "Block Everywhere" fills. It is a normal blocklist group of your own: rename it or switch it off per profile
    /// like any other.
    public static let myBlocklistName = "My Blocklist"
    /// Priority of rules made by "Allow": High, so they win over blocklists (`RulePriority.overridesBlocklist`).
    public static let destinationAllowPriority = RulePriority.overridesBlocklist

    // MARK: status

    public func status(of record: DestinationRecord, inProfile profileID: String? = nil) -> DestinationStatus {
        statuses(of: [record], inProfile: profileID)[record.key] ?? .unknown
    }
    public func statuses(of records: [DestinationRecord], inProfile profileID: String? = nil) -> [String: DestinationStatus] {
        DestinationStatus.evaluate(
            records, configuration: configuration, profileID: profileID ?? activeProfileID, groupNames: groupMetadata.mapValues(\.name), at: now)
    }

    // MARK: actions

    /// What a record's server looks like as a rule destination: a registrable domain for names, the name itself when it has none, an IP address.
    static func everywhereDestination(_ server: String) -> Destination {
        let name = server.trimmingCharacters(in: .whitespaces).lowercased()
        if IPAddressSyntax.isValid(name) { return Destination(.ip, name) }
        if let domain = AlertRuleBuilder.registrableDomain(name) { return Destination(.domain, domain) }
        return Destination(.host, name)
    }
    private static func exactDestination(_ server: String) -> Destination {
        let name = server.trimmingCharacters(in: .whitespaces).lowercased()
        return IPAddressSyntax.isValid(name) ? Destination(.ip, name) : Destination(.host, name)
    }
    private static func same(_ a: Destination?, _ b: Destination) -> Bool {
        guard let a, a.kind == b.kind, a.values == nil else { return false }
        return a.value?.lowercased() == b.value?.lowercased()
    }

    /// The rules that oppose each other for one program and server: ungrouped, naming only that program's path and that destination.
    private static func pair(_ record: DestinationRecord, _ target: Destination) -> (Rule) -> Bool {
        { r in
            r.groupID == nil && r.process?.path == record.processPath && r.process?.codeIdentifier == nil && same(r.destination, target) && r.ports == nil
                && r.helper == nil
        }
    }

    /// The "My Blocklist" group, made on first use. An existing group of that name that is not a blocklist is an error (names are unique).
    @discardableResult public func myBlocklist() throws -> RuleGroup {
        if let g = groups.first(where: { $0.isBlocklist && groupMetadata[$0.id]?.name == Self.myBlocklistName && groupMetadata[$0.id]?.kind == .local }) {
            return g
        }
        return try addGroup(
            name: Self.myBlocklistName, details: tr("Sites you blocked for every app."), kind: .local, isBlocklist: true)
    }

    /// Blocks a server for every program in every profile: a deny entry for its registrable domain (or the host, or the IP address) in
    /// "My Blocklist". Returns the entry; an entry that is already there is returned and nothing is added. Switches the list on if it was off.
    @discardableResult public func blockEverywhere(destination server: String) throws -> Rule {
        try addToMyBlocklist(Self.everywhereDestination(server))
    }
    /// Blocks exactly the site a person typed or picked, with everything under it, for every program in every profile. Unlike
    /// `blockEverywhere` it never widens `ads.example.com` to `example.com`: a person who names one site means that one.
    @discardableResult public func blockSite(_ server: String) throws -> Rule {
        let exact = Self.exactDestination(server)
        let named = exact.kind == .host && exact.value?.contains(".") == true
        return try addToMyBlocklist(named ? Destination(.domain, exact.value) : exact)
    }
    /// The entries of "My Blocklist" by name, without making the list.
    public var myBlockedRules: [Rule] {
        guard let g = blocklists.first(where: { groupMetadata[$0.id]?.name == Self.myBlocklistName }) else { return [] }
        return rules(inGroup: g.id).sorted { ($0.destination?.value ?? "") < ($1.destination?.value ?? "") }
    }
    /// The site of "My Blocklist" that already blocks `host`: itself, or a domain above it.
    public func blockedSite(covering host: String) -> String? {
        guard blocklists.contains(where: { $0.enabled && groupMetadata[$0.id]?.name == Self.myBlocklistName }) else { return nil }
        return myBlockedRules.lazy.compactMap { rule -> String? in
            guard rule.enabled != false, let target = rule.destination, let value = target.value?.lowercased() else { return nil }
            return value == host || (target.kind == .domain && host.hasSuffix("." + value)) ? value : nil
        }.first
    }
    /// `blockSite` for several at once, saved in one go. Returns the sites that were not blocked by it before.
    @discardableResult public func blockSites(_ servers: [String]) throws -> [String] {
        try guardEditing()
        let targets = servers.map { server -> Destination in
            let exact = Self.exactDestination(server)
            return exact.kind == .host && exact.value?.contains(".") == true ? Destination(.domain, exact.value) : exact
        }.filter { $0.value?.isEmpty == false }
        guard !targets.isEmpty else { return [] }
        let group = try myBlocklist()
        for value in targets.compactMap(\.value) { try dropExceptions(for: value, inList: group.id) }
        let entries = rules(inGroup: group.id)
        // An entry that was switched off blocks nothing. Blocking its site again means that it counts again.
        let off = entries.filter { entry in entry.enabled == false && targets.contains { Self.same(entry.destination, $0) } }
        if !off.isEmpty { try setEnabled(true, ruleIDs: off.map(\.id)) }
        var present = entries.compactMap(\.destination)
        var added: [Rule] = []
        for target in targets where !present.contains(where: { Self.same($0, target) }) {
            present.append(target)
            var rule = Rule(id: UUID().uuidString, action: .deny, priority: 0, destination: target)
            rule.groupID = group.id
            added.append(rule)
        }
        _ = try add(added, approved: true)
        if !group.enabled { try setGroupEnabled(true, groupID: group.id) }
        return (off + added).compactMap { $0.destination?.value }
    }
    /// Sites moved to "Sites You Blocked": what allowed them goes, and they are blocked for every app.
    @discardableResult public func blockInstead(_ names: [String]) throws -> [String] {
        try guardEditing()
        for site in allowedSites where names.contains(site.name) { try removeAllowedSite(site) }
        return try blockSites(names)
    }
    /// Sites moved to "Allowed Anyway": the lists leave them alone, and one of mine leaves "My Blocklist". A list cannot leave out an
    /// address, so addresses stay as they are and come back in `addresses`.
    @discardableResult public func allowInstead(_ names: [String]) throws -> (allowed: [String], addresses: [String]) {
        try guardEditing()
        let addresses = names.filter(IPAddressSyntax.isValid)
        var allowed: [String] = []
        for name in names where !IPAddressSyntax.isValid(name) {
            let mine = myBlockedRules.filter { $0.destination?.value?.lowercased() == name }
            // An exception that is there, for an hour or for one profile, was chosen like that: it is not made a permanent one.
            let isAllowed = allowedSites.contains { $0.name == name }
            if isAllowed, mine.isEmpty { continue }
            if !isAllowed { try allowSite(name, includesSubdomains: mine.contains { $0.destination?.kind == .domain }) }
            if !mine.isEmpty { try delete(ruleIDs: mine.map(\.id)) }
            allowed.append(name)
        }
        return (allowed, addresses)
    }
    private func addToMyBlocklist(_ target: Destination) throws -> Rule {
        try guardEditing()
        guard let value = target.value, !value.isEmpty else { throw StoreError.invalid(tr("This place has no name or address to block.")) }
        let group = try myBlocklist()
        // A person who blocks a site again no longer means the exception made for it before.
        try dropExceptions(for: value, inList: group.id)
        if let existing = rules(inGroup: group.id).first(where: { Self.same($0.destination, target) }) {
            if existing.enabled == false { try setEnabled(true, ruleIDs: [existing.id]) }
            if !group.enabled { try setGroupEnabled(true, groupID: group.id) }
            return rule(existing.id) ?? existing
        }
        var rule = Rule(id: UUID().uuidString, action: .deny, priority: 0, destination: target)
        rule.groupID = group.id
        let added = try add(rule, approved: true)
        if !group.enabled { try setGroupEnabled(true, groupID: group.id) }
        return added
    }

    /// Denies one program's connections to one server, in every profile. Allow rules this list made for the same pair are removed so the block holds.
    @discardableResult public func blockForProgram(_ record: DestinationRecord) throws -> Rule {
        try guardEditing()
        let target = Self.exactDestination(record.destination)
        let pair = Self.pair(record, target)
        let opposing = rules.filter { $0.action == .allow && pair($0) }.map(\.id)
        if let existing = rules.first(where: { $0.action == .deny && $0.profileID == nil && pair($0) }) {
            if !opposing.isEmpty { try delete(ruleIDs: opposing) }
            if existing.enabled == false {
                var on = existing
                on.enabled = nil
                try update(on)
                return on
            }
            return existing
        }
        var rule = Rule(id: UUID().uuidString, action: .deny, priority: 0, destination: target)
        rule.process = IdentityPattern(path: record.processPath)
        rule.direction = .outgoing
        rule.notes = "Created from History: \(record.processName) to \(record.destination)."
        if !opposing.isEmpty { try delete(ruleIDs: opposing) }
        return try add(rule, approved: true)
    }

    /// Lets one program reach one server. With a profile it applies only while that profile is active; without, in every profile (and a block
    /// made by `blockForProgram` for the pair is removed). Its priority is High, so it overrides blocklists.
    @discardableResult public func allow(_ record: DestinationRecord, inProfile profileID: String?) throws -> Rule {
        try guardEditing()
        if let profileID, !profiles.contains(where: { $0.id == profileID }) { throw StoreError.notFound }
        let target = Self.exactDestination(record.destination)
        let pair = Self.pair(record, target)
        if profileID == nil {
            let opposing = rules.filter { $0.action == .deny && $0.profileID == nil && pair($0) }.map(\.id)
            if !opposing.isEmpty { try delete(ruleIDs: opposing) }
        }
        if let existing = rules.first(where: {
            $0.action == .allow && $0.profileID == profileID && pair($0) && ($0.priority ?? 0) >= Self.destinationAllowPriority
        }) {
            if existing.enabled == false {
                var on = existing
                on.enabled = nil
                try update(on)
                return on
            }
            return existing
        }
        var rule = Rule(id: UUID().uuidString, action: .allow, priority: Self.destinationAllowPriority, destination: target)
        rule.process = IdentityPattern(path: record.processPath)
        rule.direction = .outgoing
        rule.profileID = profileID
        rule.notes = "Created from History: \(record.processName) to \(record.destination)."
        return try add(rule, approved: true)
    }
}

// MARK: the CSV file

extension DestinationLog {
    public var fileExists: Bool { fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    /// The path with `~` for the home folder, for display.
    public var displayPath: String { fileURL.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? tr("Not saved to a file") }
    /// Numbers, when it is installed. The Open button names it; otherwise the file opens in the default app for CSV files.
    public static var spreadsheetURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iWork.Numbers") }

    /// Writes pending rows, then shows the file in Finder (the folder when the file is not there yet). Returns false when there is nothing to show.
    @discardableResult public func showInFinder() -> Bool {
        saveIfNeeded()
        guard let fileURL else { return false }
        if fileExists {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            return true
        }
        let folder = fileURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        NSWorkspace.shared.open(folder)
        return true
    }
    /// Opens the CSV in Numbers when installed, else in the default app. Returns false when there is no file yet.
    @discardableResult public func openInSpreadsheet() -> Bool {
        saveIfNeeded()
        guard let fileURL, fileExists else { return false }
        if let numbers = Self.spreadsheetURL {
            NSWorkspace.shared.open([fileURL], withApplicationAt: numbers, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(fileURL)
        }
        return true
    }
    /// Saves a copy of these rows (all of them by default) as a CSV file anywhere. The log's own file is untouched.
    public func export(_ rows: [DestinationRecord]? = nil, to url: URL) throws {
        try Data(Self.csv(rows ?? records).utf8).write(to: url, options: .atomic)
    }
    /// Forgets every row and writes the empty file at once, so the CSV on disk matches.
    public func clearAndSave() {
        clear()
        saveIfNeeded()
    }
}
