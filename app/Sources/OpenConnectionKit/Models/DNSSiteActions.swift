import Foundation
import PolicyCore
import PolicyWire

/// What a name in the DNS log or on the dashboard can still be told: the lists can leave it out, or it can go on Sites You Blocked.
enum DNSSiteAccess: Equatable {
    /// Blocked by a list, or nothing is known against it.
    case open
    /// Left out of the lists by an earlier "Allow".
    case allowed
    /// On Sites You Blocked.
    case blocked
    /// A rule of the person's own blocks it. Allowing a site only takes away the lists' word, so the rule has to be changed.
    case ownRule
}

extension RuleRepository {
    func siteAccess(of name: String, blockedBy ruleID: String? = nil) -> DNSSiteAccess {
        let name = name.lowercased()
        let covered = { (site: String) in Self.isCovered(name, by: site) }
        let deciding = ruleID.flatMap { rule($0) }
        let list = blocklists.first { $0.id == deciding?.groupID }?.id
        let allowed = allowedSites.contains { site in
            (site.name == name || site.includesSubdomains && covered(site.name)) && (site.profiles?.contains { $0 == activeProfileID } ?? true)
                // A list added after the "Allow" still blocks the name, and can still be told to leave it out.
                && (list.map(site.lists.contains) ?? true)
        }
        if allowed { return .allowed }
        if deciding?.action == .deny, list == nil { return .ownRule }
        let mine = ownBlocklist.flatMap { group($0.id, appliesIn: activeProfileID) ? $0 : nil }
        return mine.map { names(name, $0) } == true ? .blocked : .open
    }
    private static func isCovered(_ name: String, by site: String) -> Bool { name == site || name.hasSuffix("." + site) }
    /// Whether an entry of `list` that is switched on is about `name` or a domain above it.
    private func names(_ name: String, _ list: RuleGroup) -> Bool {
        rules(inGroup: list.id).contains { $0.enabled != false && $0.destination?.value.map { Self.isCovered(name, by: $0.lowercased()) } == true }
    }
    /// The name in "Allowed Anyway" that lets `site` through `list` now: its own, or one above it with everything under it. Exceptions are stored
    /// in the `xn--` form of a name.
    func allowance(of site: String, in list: RuleGroup) -> String? {
        guard let name = HostnameNormalizer.aceName(site, trailingDot: .stripOne) else { return nil }
        return list.exceptions?.first {
            !$0.hasExpired(at: now) && $0.holds(inProfile: activeProfileID)
                && ($0.name == name || $0.includesSubdomains == true && Self.isCovered(name, by: $0.name))
        }?.name
    }
    func siteAccess(of entry: DNSLogEntry) -> DNSSiteAccess { siteAccess(of: entry.name, blockedBy: entry.ruleID) }

    /// What to say once `sites` are on Sites You Blocked: `said`, unless the list does not count in this profile or a stronger rule still lets an
    /// app reach one of them.
    func told(_ said: String, blocked sites: [String]) -> String {
        let others = blocklists.filter { $0.id != ownBlocklist?.id && group($0.id, appliesIn: activeProfileID) }
        if let list = ownBlocklist, list.enabled, !group(list.id, appliesIn: activeProfileID),
            sites.contains(where: { site in !others.contains { names(site.lowercased(), $0) && allowance(of: site, in: $0) == nil } })
        {
            return tr("Not blocked while the profile “%@” is on", profiles.first { $0.id == activeProfileID }?.name ?? "")
        }
        let names = Set(sites.map { $0.lowercased() })
        let entries = myBlockedRules.filter { $0.destination?.value.map { names.contains($0.lowercased()) } == true }
        guard let ranking = ranking(inProfile: activeProfileID, readSignature: { CodeSignatureInfo.known(path: $0) }) else { return said }
        let reached = entries.filter { entry in
            var asked = entry
            asked.groupID = nil
            return !ranking.isUnopposed(asked, for: [])
        }.compactMap { $0.destination?.value }
        guard !reached.isEmpty else { return said }
        let problem = tr("Another rule still allows %@.", reached.joined(separator: ", "))
        return sites.count == 1 ? problem : said + " " + problem
    }
}

/// "Allow" and "Block" for names the DNS pages show. Both can be taken back, and both say what they did.
@MainActor enum DNSSiteActions {
    static func allow(_ names: [String], in repository: RuleRepository, history: ChangeHistory) throws {
        let said = names.count == 1 ? tr("Allowed %@.", names[0]) : tr("Allowed %lld sites.", count: names.count)
        try act(tr("Allow Site"), saying: { said }, history: history) { for name in names { try repository.allowSite(name) } }
    }
    static func block(_ picked: [String], in repository: RuleRepository, history: ChangeHistory) throws {
        let names = Set(picked.map { SiteEntry.toBlock($0.lowercased()) }).sorted()
        guard !names.isEmpty else { return }
        let said =
            names.count == 1
            ? String(format: tr("Blocked %@ for every app. It is in Sites You Blocked."), names[0])
            : String(format: tr("Blocked %d sites for every app. They are in Sites You Blocked."), names.count)
        // Asked before blocking, which changes what there is to say.
        let saying = repository.saying(said, blocking: names)
        try act(tr("Block Site"), saying: { repository.told(saying, blocked: names) }, history: history) {
            for name in names { try repository.blockSite(name) }
        }
    }
    /// The names of these log entries that "Allow" or "Block" would change. None while editing is locked.
    static func changeable(_ entries: [DNSLogEntry], block: Bool, in repository: RuleRepository, locked: Bool) -> [String] {
        guard !locked else { return [] }
        let useful = entries.filter { entry in
            let now = repository.siteAccess(of: entry)
            return SiteEntry.host(in: entry.name) != nil && now != .ownRule && now != (block ? .blocked : .allowed)
        }
        return Set(useful.map { $0.name.lowercased() }).sorted()
    }
    /// "Allow" or "Block" for picked log entries. Those it would not change are left alone.
    static func change(_ entries: [DNSLogEntry], block: Bool, in repository: RuleRepository, locked: Bool, history: ChangeHistory) throws {
        let names = changeable(entries, block: block, in: repository, locked: locked)
        guard !names.isEmpty else { return }
        if block {
            try self.block(names, in: repository, history: history)
        } else {
            try allow(names, in: repository, history: history)
        }
    }
    private static func act(_ name: String, saying text: () -> String, history: ChangeHistory, _ change: () throws -> Void) throws {
        var said = ""
        try history.perform(
            name,
            telling: { _ in
                said = text()
                return said
            }, change)
        // Answered also when everything was that way already.
        if history.said?.text != said { history.say(said) }
    }
}
