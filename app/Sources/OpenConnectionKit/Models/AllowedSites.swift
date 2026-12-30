import Foundation
import PolicyCore

/// A site that gets through although blocklists name it. One row, however many lists leave it out.
public struct AllowedSite: Identifiable, Equatable, Sendable {
    public let name: String
    public let includesSubdomains: Bool
    /// The profiles it holds in; nil is always.
    public let profiles: [String]?
    public let expiresAt: Date?
    /// The blocklists that leave it out, in the order of the lists.
    public internal(set) var lists: [String]
    public var id: String {
        [name, String(includesSubdomains), (profiles ?? []).joined(separator: ","), "\(expiresAt?.timeIntervalSince1970 ?? 0)"].joined(separator: "|")
    }

    init(_ exception: ListException, list: String) {
        name = exception.name
        includesSubdomains = exception.includesSubdomains == true
        profiles = exception.profiles
        expiresAt = exception.expiresAt
        lists = [list]
    }
    func matches(_ e: ListException) -> Bool {
        e.name == name && (e.includesSubdomains == true) == includesSubdomains && e.profiles == profiles && e.expiresAt == expiresAt
    }
}

/// Exceptions from the blocklists (`RuleGroup.exceptions`). One takes the lists' word away for a name and grants nothing: a rule of the user's,
/// a list it was not made for, or "Block Everything" still blocks the site.
extension RuleRepository {
    /// The exceptions in force, by name. Ended ones are left out.
    public var allowedSites: [AllowedSite] {
        var sites: [AllowedSite] = []
        for group in blocklists {
            for exception in group.exceptions ?? [] where !exception.hasExpired(at: now) {
                if let i = sites.firstIndex(where: { $0.matches(exception) }) {
                    sites[i].lists.append(group.id)
                } else {
                    sites.append(AllowedSite(exception, list: group.id))
                }
            }
        }
        return sites.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// Leaves a site out of blocklists: exactly this name unless `includesSubdomains`, in every list unless `lists` names some. An exception for
    /// the same name is replaced, so the last answer counts, and ended ones go.
    public func allowSite(
        _ server: String, includesSubdomains: Bool = false, lists: Set<String>? = nil, profiles: [String]? = nil, until end: Date? = nil
    ) throws {
        guard let host = SiteEntry.host(in: server), !IPAddressSyntax.isValid(host), let name = HostnameNormalizer.aceName(host, trailingDot: .stripOne) else {
            throw StoreError.invalid(tr("Enter the name of a site, like example.com."))
        }
        if let end, end <= now { throw StoreError.invalid(tr("Choose a time that is still to come.")) }
        try editExceptions { group, exceptions in
            guard lists?.contains(group.id) ?? true else { return }
            exceptions.removeAll { $0.hasExpired(at: now) || ($0.name == name && $0.profiles == profiles) }
            exceptions.append(
                ListException(
                    id: ListException.freeID(for: name, in: exceptions), name: name, includesSubdomains: includesSubdomains ? true : nil, profiles: profiles,
                    expiresAt: end))
        }
    }
    /// The lists apply to the site again.
    public func removeAllowedSite(_ site: AllowedSite) throws {
        try editExceptions { group, exceptions in
            if site.lists.contains(group.id) { exceptions.removeAll(where: site.matches) }
        }
    }
    func dropExceptions(for name: String, inList id: String) throws {
        try editExceptions { group, exceptions in
            if group.id == id { exceptions.removeAll { $0.name == name.lowercased() } }
        }
    }
    /// Whether an entry of a blocklist decided this connection.
    public func isOnBlocklist(_ c: MonitorConnection) -> Bool { c.ruleID.map { !listed(among: [$0]).isEmpty } ?? false }
    /// Those of `ruleIDs` that are entries of a blocklist. A rule that is not here while a list is not loaded is taken for one of its
    /// entries: every other rule is always here.
    private func listed(among ruleIDs: Set<String>) -> Set<String> {
        let lists = Set(blocklists.map(\.id))
        let here = policy.rules.rules(withIDs: ruleIDs)
        let entries = here.filter { $0.groupID.map(lists.contains) == true }.map(\.id)
        return link?.holdsPartialBlocklists == true ? ruleIDs.subtracting(here.map(\.id)).union(entries) : Set(entries)
    }
    var listedRules: ListedRules {
        let lists = Set(blocklists.map(\.id))
        var counts = policy.rules.countsByGroup.filter { lists.contains($0.key) }
        for id in lists { if let more = link?.entriesNotLoaded(in: id) { counts[id, default: 0] += more } }
        return ListedRules(counts: counts) { [weak self] in self?.listed(among: $0) ?? [] }
    }

    /// Changes the exceptions of the blocklists and sends the lists that changed.
    private func editExceptions(_ change: (RuleGroup, inout [ListException]) -> Void) throws {
        try guardEditing()
        var candidate = policy
        var changed: [RuleGroup] = []
        for i in (candidate.groups ?? []).indices {
            guard let group = candidate.groups?[i], group.isBlocklist else { continue }
            let old = group.exceptions ?? []
            var new = old
            change(group, &new)
            guard new != old else { continue }
            candidate.groups?[i].exceptions = new.isEmpty ? nil : new
            if let group = candidate.groups?[i] { changed.append(group) }
        }
        guard !changed.isEmpty else { return }
        try commit(candidate)
        emit(changed.map { .upsertGroup($0) })
    }
}
