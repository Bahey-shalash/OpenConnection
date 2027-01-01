import Foundation
import AppKit
import PolicyCore

/// Whether the rules in force today let a program reach a server, for the Destinations list. It is worked out with the
/// policy engine on a made-up flow for the recorded program, server and port, so it follows the same precedence as live
/// traffic. Rules that name a program by signature are matched when the caller passes the recorded path with its signature.
public struct DestinationStatus: Equatable, Sendable {
    public enum Kind: String, Sendable { case blocked, allowed, unknown }
    public var kind: Kind
    /// Name of the blocklist that decided, when one did.
    public var blocklistName: String?
    /// The deciding rule (for a blocklist, the entry's rule).
    public var ruleID: String?
    /// One line for a tooltip or the detail panel, already localised.
    public var detail: String
    public static let unknown = DestinationStatus(kind: .unknown, blocklistName: nil, ruleID: nil, detail: tr("No rule covers this site yet"))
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
        subjects: [String: AppSubject] = [:], localRanges: [String] = [], at now: Date
    )
        -> [String: DestinationStatus]
    {
        let unknowns = Dictionary(records.map { ($0.key, DestinationStatus.unknown) }, uniquingKeysWith: { a, _ in a })
        guard let policy = try? configuration.enforcedPolicy(forProfile: profileID, localRanges: localRanges), var engine = try? PolicyEngine(policy: policy)
        else { return unknowns }
        var result: [String: DestinationStatus] = [:]
        for record in records {
            let address = record.addresses.first ?? (IPAddressSyntax.isValid(record.destination) ? record.destination : "0.0.0.0")
            let named = !IPAddressSyntax.isValid(record.destination)
            let subject = subjects[record.processPath] ?? AppSubject(path: record.processPath)
            func answer(to process: ProcessIdentity) -> Decision {
                engine.evaluate(
                    Flow(
                        id: "destination-" + record.key, process: process, userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: address,
                        remotePort: record.ports.first ?? 443, verifiedHostnames: named ? [record.destination] : nil, profileID: profileID, timestamp: now))
            }
            var d = answer(to: subject.process)
            if d.action == .deny, let unchecked = subject.unchecked { d = answer(to: unchecked) }
            let decided = d.selectionStatus != .operationMode && d.selectionStatus != .filterDisabled && d.selectionStatus != .unresolved
            guard decided, d.action != .ask else {
                result[record.key] = .unknown
                continue
            }
            var status = DestinationStatus(kind: d.action == .deny ? .blocked : .allowed, blocklistName: nil, ruleID: d.ruleID, detail: "")
            if let hit = d.blocklistHit, d.action == .deny {
                status.blocklistName = hit.groupID.flatMap { groupNames[$0] }
                status.detail = tr("Blocklist: %@", status.blocklistName ?? hit.entry ?? "")
            } else if let id = d.ruleID, let rule = policy.rules.rule(id) {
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
    /// Name of the list that "Block for Every App" fills. It is a normal blocklist group of your own: rename it or switch it off per profile
    /// like any other.
    public static let myBlocklistName = "My Blocklist"
    /// The name a person reads for a group. Their own list of sites is stored under `myBlocklistName`, so that saved data stays readable, and
    /// is called like the card that holds it.
    static func shownName(_ meta: GroupMetadata) -> String {
        meta.name == myBlocklistName && meta.kind == .local ? tr("Sites You Blocked") : BuiltInBlocklists.shownName(meta) ?? meta.name
    }
    var shownGroupNames: [String: String] { groupMetadata.mapValues(Self.shownName) }
    /// Priority of rules made by "Allow": High, so they win over blocklists (`RulePriority.overridesBlocklist`).
    public static let destinationAllowPriority = RulePriority.overridesBlocklist

    // MARK: status

    public func status(of record: DestinationRecord, inProfile profileID: String? = nil) -> DestinationStatus {
        statuses(of: [record], inProfile: profileID)[record.key] ?? .unknown
    }
    public func statuses(of records: [DestinationRecord], inProfile profileID: String? = nil) -> [String: DestinationStatus] {
        let subjects = Dictionary(records.map { ($0.processPath, subject(of: $0.processPath) { _ in nil }) }, uniquingKeysWith: { a, _ in a })
        return DestinationStatus.evaluate(
            records, configuration: configuration, profileID: profileID ?? activeProfileID, groupNames: shownGroupNames, subjects: subjects,
            localRanges: settings.monitor.additionalLocalRanges, at: now)
    }

    // MARK: actions

    private static func exactDestination(_ server: String) -> Destination {
        let name = server.trimmingCharacters(in: .whitespaces).lowercased()
        return IPAddressSyntax.isValid(name) ? Destination(.ip, name) : Destination(.host, name)
    }
    private static func same(_ a: Destination?, _ b: Destination) -> Bool {
        guard let a, a.kind == b.kind, a.values == nil else { return false }
        return a.value?.lowercased() == b.value?.lowercased()
    }

    /// The rules that oppose each other for one program and server: ungrouped, naming only that program, by its path or its signature, and that
    /// destination. The signature is read only for a rule that names one.
    private func pair(_ record: DestinationRecord, _ target: Destination, readSignature: @escaping (String) -> CodeSignatureInfo?) -> (Rule) -> Bool {
        { [self] r in
            guard r.presentation == nil, r.groupID == nil, Self.same(r.destination, target), r.ports == nil, r.helper == nil, let process = r.process else {
                return false
            }
            if process.codeIdentifier == nil { return AppSubject.isSame(process.path, record.processPath) }
            // One by its path as well is of this program alone too.
            guard process.path == nil || AppSubject.isSame(process.path, record.processPath) else { return false }
            var signed = process
            signed.path = nil
            return signed == subject(of: record.processPath, signature: readSignature).signed
        }
    }

    /// Whether a rule decides about this app at this site and about nothing else, so that it can go without changing more.
    func isOnly(_ rule: Rule, about record: DestinationRecord) -> Bool {
        pair(record, Self.exactDestination(record.destination), readSignature: CodeSignatureInfo.known)(rule)
    }

    /// The list "My Blocklist", when there is one. A list from a file or the web may have the same name.
    var ownBlocklist: RuleGroup? {
        blocklists.first { groupMetadata[$0.id]?.name == Self.myBlocklistName && groupMetadata[$0.id]?.kind == .local }
    }
    /// The "My Blocklist" group, made on first use. An existing group of that name that is not a blocklist is an error (names are unique).
    @discardableResult public func myBlocklist() throws -> RuleGroup {
        if let ownBlocklist { return ownBlocklist }
        return try addGroup(
            name: Self.myBlocklistName, details: tr("Sites you blocked for every app."), kind: .local, isBlocklist: true)
    }

    /// Blocks exactly the site a person typed or picked, with everything under it, for every program in every profile. It never
    /// widens `ads.example.com` to `example.com`: a person who names one site means that one. Returns the entry of "My Blocklist"; one that is
    /// there already is returned and nothing is added. Switches the list on if it was off.
    @discardableResult public func blockSite(_ server: String) throws -> Rule {
        let exact = Self.exactDestination(server)
        let named = exact.kind == .host && exact.value?.contains(".") == true
        return try addToMyBlocklist(named ? Destination(.domain, exact.value) : exact)
    }
    /// The entries of "My Blocklist" by name, without making the list.
    public var myBlockedRules: [Rule] {
        guard let g = ownBlocklist else { return [] }
        return rules(inGroup: g.id).sorted { ($0.destination?.value ?? "") < ($1.destination?.value ?? "") }
    }
    /// The site of "My Blocklist" that already blocks `host`: itself, or a domain above it. None while an exception lets `host` through now.
    public func blockedSite(covering host: String) -> String? {
        guard let list = ownBlocklist, list.enabled,
            !exceptions(covering: host, inList: list.id).contains(where: { !$0.hasExpired(at: now) && $0.holds(inProfile: activeProfileID) })
        else { return nil }
        return myBlockedRules.lazy.compactMap { rule -> String? in
            guard rule.enabled != false, let target = rule.destination, let value = target.value?.lowercased() else { return nil }
            return value == host || (target.kind == .domain && host.hasSuffix("." + value)) ? value : nil
        }.first
    }
    /// Those of `names` that "Block for Every App" still changes something for. A site that is allowed for another profile or for some lists is
    /// one of them, even if a domain above it is blocked now.
    func leftToBlock(_ names: [String]) -> [String] {
        let allowed = Set(allowedSites.map(\.name))
        return names.filter { name in
            allowed.contains(name) || Self.wwwName(of: Self.ace(name)).map(allowed.contains) == true || blockedSite(covering: name) == nil
        }
    }
    /// The site that blocks `host` when nothing is left to do for it.
    func settledSite(covering host: String) -> String? { leftToBlock([host]).isEmpty ? blockedSite(covering: host) : nil }
    /// `blockSite` for several at once, saved in one go. Returns the sites that were not blocked by it before.
    @discardableResult public func blockSites(_ servers: [String]) throws -> [String] {
        try guardEditing()
        let targets = servers.map { server -> Destination in
            let exact = Self.exactDestination(server)
            return exact.kind == .host && exact.value?.contains(".") == true ? Destination(.domain, exact.value) : exact
        }.filter { $0.value?.isEmpty == false }
        guard !targets.isEmpty else { return [] }
        let group = try myBlocklist()
        for value in targets.compactMap(\.value) { try dropExceptions(covering: value, inList: group.id) }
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
        let ended = Set(names + names.compactMap { Self.wwwName(of: Self.ace($0)) })
        for site in allowedSites where ended.contains(site.name) { try removeAllowedSite(site) }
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
    /// The exceptions of a list that let `site` through: the one for its name, and one for a domain above it with everything under it.
    /// Exceptions are stored in the `xn--` form of a name.
    private func exceptions(covering site: String, inList id: String) -> [ListException] {
        let name = Self.ace(site)
        return (groups.first { $0.id == id }?.exceptions ?? []).filter {
            $0.name == name || ($0.includesSubdomains == true && name.hasSuffix("." + $0.name))
        }
    }
    /// The `www` name that is blocked as `site` wherever it is picked (`SiteEntry.toBlock`). An exception for it has to end with the one for
    /// `site`, or the very name that was picked would still get through.
    private static func wwwName(of site: String) -> String? {
        let name = "www." + site
        return SiteEntry.toBlock(name) == site ? name : nil
    }
    private static func ace(_ name: String) -> String { HostnameNormalizer.aceName(name, trailingDot: .stripOne) ?? name }
    private static func isUnder(_ name: String, _ domain: String) -> Bool { name == domain || name.hasSuffix("." + domain) }
    /// Left out in every profile and for good, so the entries of its list under it do nothing.
    private static func isForGood(_ e: ListException) -> Bool { e.profiles == nil && e.expiresAt == nil }

    private func dropExceptions(covering site: String, inList id: String) throws {
        let name = Self.ace(site)
        for e in exceptions(covering: site, inList: id) {
            // The entries under a domain that was left out did nothing. They go, or without the exception they would close the sites beside
            // `site` again.
            if e.name != name, Self.isForGood(e) {
                let idle = rules(inGroup: id).filter { entry in
                    guard entry.enabled != false, let value = entry.destination?.value.map(Self.ace) else { return false }
                    return Self.isUnder(value, e.name) && !Self.isUnder(value, name)
                }
                if !idle.isEmpty { try delete(ruleIDs: idle.map(\.id)) }
            }
            try dropExceptions(for: e.name, inList: id)
        }
        if let www = Self.wwwName(of: name) { try dropExceptions(for: www, inList: id) }
    }
    /// `text`, and after it the domains left out of the lists that blocking `sites` closes again as a whole, because an entry of
    /// "My Blocklist" stays over them, and the sites below that go on getting through. Ask before blocking.
    public func saying(_ text: String, blocking sites: [String]) -> String {
        guard let list = ownBlocklist else { return text }
        let entries = rules(inGroup: list.id).filter { $0.enabled != false }.compactMap(\.destination)
        let inForce = (list.exceptions ?? []).filter { !$0.hasExpired(at: now) && $0.holds(inProfile: activeProfileID) }.map(\.name)
        var (ended, left): (Set<String>, Set<String>) = ([], [])
        for site in sites {
            let (name, www) = (Self.ace(site), Self.wwwName(of: Self.ace(site)))
            if let www, inForce.contains(www) { ended.insert(www) }
            left.formUnion(inForce.filter { $0 != name && $0 != www && Self.isUnder($0, name) })
            for e in exceptions(covering: site, inList: list.id) where e.name != Self.ace(site) && !e.hasExpired(at: now) {
                let closes = entries.contains { entry in
                    guard let value = entry.value.map(Self.ace) else { return false }
                    return entry.kind == .domain && e.name.hasSuffix("." + value) || !Self.isForGood(e) && Self.isUnder(value, e.name)
                }
                if closes { ended.insert(e.name) }
            }
        }
        var parts = [text]
        if !ended.isEmpty { parts.append(tr("%@ is no longer allowed.", ended.sorted().joined(separator: ", "))) }
        // An exception for a site below the blocked one was made on purpose and stays.
        left.subtract(ended)
        if !left.isEmpty { parts.append(tr("Allowed Anyway") + ": " + left.sorted().joined(separator: ", ") + ".") }
        return parts.joined(separator: " ")
    }
    private func addToMyBlocklist(_ target: Destination) throws -> Rule {
        try guardEditing()
        guard let value = target.value, !value.isEmpty else { throw StoreError.invalid(tr("This site has no name or address to block.")) }
        let group = try myBlocklist()
        // A person who blocks a site again no longer means the exception made for it before.
        try dropExceptions(covering: value, inList: group.id)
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
    @discardableResult public func blockForProgram(
        _ record: DestinationRecord, readSignature: @escaping (String) -> CodeSignatureInfo? = { CodeSignatureInfo.known(path: $0) }
    ) throws -> Rule {
        try guardEditing()
        let target = Self.exactDestination(record.destination)
        let pair = pair(record, target, readSignature: readSignature)
        let rule = rule(.deny, record, target, IdentityPattern(path: record.processPath))
        let opposing = rules.filter { $0.action == .allow && $0.enabled != false && pair($0) && Self.isAboutWhatGoesOut($0) }.map(\.id)
        let existing = rules.individual.first {
            $0.action == .deny && $0.profileID == nil && pair($0) && Self.coversAll($0) && Self.isNamedAlike($0, rule) && !rules.isSecond($0.id)
        }
        return try decide(rule, for: record, existing: existing, removing: opposing, readSignature: readSignature)
    }

    /// Lets one program reach one server. With a profile it applies only while that profile is active; without, in every profile (and a block
    /// made by `blockForProgram` for the pair is removed). Its priority is at least High, so it overrides blocklists.
    @discardableResult public func allow(
        _ record: DestinationRecord, inProfile profileID: String?,
        readSignature: @escaping (String) -> CodeSignatureInfo? = { CodeSignatureInfo.known(path: $0) }
    ) throws -> Rule {
        try guardEditing()
        if let profileID, !profiles.contains(where: { $0.id == profileID }) { throw StoreError.notFound }
        let target = Self.exactDestination(record.destination)
        let pair = pair(record, target, readSignature: readSignature)
        var rule = rule(.allow, record, target, self.pattern(for: record.processPath, signature: readSignature))
        let opposing =
            profileID == nil
            ? rules.filter { $0.action == .deny && $0.enabled != false && $0.profileID == nil && pair($0) && Self.isAboutWhatGoesOut($0) }.map(\.id) : []
        let existing = rules.first {
            $0.action == .allow && $0.profileID == profileID && pair($0) && Self.coversAll($0) && Self.isNamedAlike($0, rule)
                && ($0.priority ?? 0) >= Self.destinationAllowPriority && !rules.isSecond($0.id)
        }
        rule.priority = Self.destinationAllowPriority
        rule.profileID = profileID
        return try decide(rule, for: record, existing: existing, removing: opposing, readSignature: readSignature)
    }

    /// About what this person's programs send: only such a rule is an action's to take away.
    private static func isAboutWhatGoesOut(_ r: Rule) -> Bool { r.direction != .incoming && (r.userID == nil || r.userID == getuid()) }
    /// Both by path or both by signature: one by signature matches only where the filter could check it, so it does not stand for one by path.
    private static func isNamedAlike(_ old: Rule, _ new: Rule) -> Bool { (old.process?.codeIdentifier == nil) == (new.process?.codeIdentifier == nil) }
    /// For good, and of all of that: only such a rule stands for the one an action would make.
    private static func coversAll(_ r: Rule) -> Bool {
        isAboutWhatGoesOut(r) && r.lifetime == nil && r.transport == nil && r.protocolNumber == nil
    }

    private func rule(_ action: Action, _ record: DestinationRecord, _ target: Destination, _ process: IdentityPattern) -> Rule {
        var rule = Rule(id: UUID().uuidString, action: action, priority: RulePriority.regular, destination: target)
        rule.process = process
        rule.direction = .outgoing
        rule.notes = tr("Created from History: %@ to %@.", record.processName, record.destination)
        return rule
    }

    /// Ranks `rule` against the rules in force, as the menu bar and the Map do, and saves it, as `existing` where there is one: that keeps its
    /// notes, and a rank it was given. Says so when a rule that is not this action's to touch still decides.
    private func decide(
        _ rule: Rule, for record: DestinationRecord, existing: Rule?, removing: [String], readSignature: @escaping (String) -> CodeSignatureInfo?
    ) throws -> Rule {
        let connections = Self.connections(of: record, at: now)
        func ranking() -> TemporaryVerdictRanking? {
            var ranking = self.ranking(inProfile: rule.profileID ?? activeProfileID, readSignature: readSignature, isIntact: CodeSignatureInfo.isIntact)
            ranking?.programs = [record.processPath]
            return ranking
        }
        let change =
            ranking()?.change(for: rule, over: connections, removing: removing + [existing?.id].compactMap { $0 })
            ?? TemporaryVerdictRanking.Change(add: rule, remove: removing)
        var (first, second, replaced) = (change.add, change.second, change.remove)
        if let existing {
            (first.id, first.notes) = (existing.id, existing.notes)
            second?.id = RulePair.partner(of: existing.id)
            let rank = max(first.priority ?? RulePriority.regular, existing.priority ?? RulePriority.regular)
            first.priority = rank
            second?.priority = rank
            replaced.removeAll { RulePair.first(of: $0) == existing.id }
        }
        for rule in [first, second].compactMap({ $0 }) where self.rule(rule.id) != rule {
            if self.rule(rule.id) == nil { try add(rule, approved: true) } else { try update(rule) }
        }
        if !replaced.isEmpty { try delete(ruleIDs: replaced) }
        if !change.isProven, ranking()?.holds(first, for: connections) == false {
            let app = AppName.ofProcess(record.processPath)
            throw StoreError.invalid(rule.action == .allow ? tr("Another rule still blocks %@.", app) : tr("Another rule still allows %@.", app))
        }
        return first
    }
    /// What the row stands for, as the ranking is asked about it: each address it was seen at, under its name.
    static func connections(of record: DestinationRecord, at now: Date) -> [MonitorConnection] {
        let isAddress = IPAddressSyntax.isValid(record.destination)
        let addresses = isAddress || record.addresses.isEmpty ? [record.destination] : record.addresses
        return addresses.map { address in
            var connection = MonitorConnection(
                id: record.key, processPath: record.processPath, host: isAddress ? nil : record.destination.lowercased(), remoteAddress: address,
                remotePort: record.ports.first, firstSeen: now)
            connection.userID = record.userID
            return connection
        }
    }
}

// MARK: the CSV export

extension DestinationLog {
    /// Saves a copy of these rows (all of them by default) as a CSV file the person chose. Nothing else is written.
    public func export(_ rows: [DestinationRecord]? = nil, to url: URL) throws {
        try Data(Self.csv(rows ?? records).utf8).write(to: url, options: .atomic)
    }
}
