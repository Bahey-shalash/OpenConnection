import Foundation
import PolicyCore
import PolicyWire

extension RuleRepository {
    // MARK: profiles
    public func addProfile(_ profile: Profile) throws {
        try guardEditing()
        try commit(policy, profiles: profiles + [profile])
        emit([.upsertProfile(profile)])
    }
    public func updateProfile(_ profile: Profile) throws {
        try guardEditing()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { throw StoreError.notFound }
        var next = profiles
        next[i] = profile
        try commit(policy, profiles: next)
        if profile.id == activeProfileID { link?.activeProfileModeChanged(to: profile.mode) }
        emit([.upsertProfile(profile)])
    }
    /// Whether deleting the profile leaves something to decide: what becomes of its rules.
    func hasRules(inProfile id: String) -> Bool { policy.rules.individual.contains { $0.profileID == id } }
    public func deleteProfile(_ id: String, deleteRules: Bool) throws {
        try guardEditing()
        var candidate = policy
        let members = candidate.rules.individual.filter { $0.profileID == id }.map(\.id)
        if deleteRules {
            candidate.rules = candidate.rules.mapIndividual { $0.profileID == id ? nil : $0 }
        } else {
            candidate.rules = candidate.rules.mapIndividual { rule in
                var rule = rule
                if rule.profileID == id { (rule.profileID, rule.enabled) = (nil, false) }
                return rule
            }
        }
        // A site allowed in this profile alone is allowed nowhere now, and one without profiles would be allowed everywhere.
        var changed: [RuleGroup] = []
        for i in (candidate.groups ?? []).indices {
            guard var group = candidate.groups?[i], group.exceptions?.contains(where: { $0.profiles?.contains(id) == true }) == true else { continue }
            let left = (group.exceptions ?? []).compactMap { exception -> ListException? in
                var exception = exception
                exception.profiles?.removeAll { $0 == id }
                return exception.profiles?.isEmpty == true ? nil : exception
            }
            group.exceptions = left.isEmpty ? nil : left
            candidate.groups?[i] = group
            changed.append(group)
        }
        try commit(candidate, profiles: profiles.filter { $0.id != id })
        if deleteRules { for m in members { ruleMetadata.removeValue(forKey: m) } } else { approveNot(members) }
        let ofRules: [ConfigurationOperation] =
            deleteRules ? members.map { .deleteRule(id: $0) } : members.compactMap { m in rule(m).map { .upsertRule($0) } }
        emit(ofRules + changed.map { .upsertGroup($0) } + [.deleteProfile(id: id)])
        dropUnfinishedDNSServer(ofProfile: id)
        if activeProfileID == id { activeProfileID = nil }
        persist()
    }

    /// A server of its own that was never finished would stop every later DNS change, and no page shows it once the profile is gone.
    private func dropUnfinishedDNSServer(ofProfile id: String) {
        guard let own = settings.dns.profileResolvers[id],
            [own.primary, own.secondary].compactMap({ $0 }).contains(where: { !$0.encryptionProblems().isEmpty })
        else { return }
        settings.dns.setMode(.base, forProfile: id)
    }

    // MARK: whole-policy operations
    public func replace(with policy: Policy, profiles: [Profile] = [], groupNames: [String: String] = [:]) throws {
        try guardEditing()
        try requireCompleteForReplacement()
        try commit(policy, profiles: profiles)
        ruleMetadata = Dictionary(uniqueKeysWithValues: ordinaryRules.map { ($0.id, RuleMetadata(createdAt: now)) })
        for g in policy.groups ?? [] where groupMetadata[g.id] == nil { groupMetadata[g.id] = GroupMetadata(name: groupNames[g.id] ?? g.id) }
        emit([.replaceConfiguration(configuration)])
        persist()
        onReplaced()
    }
    public func exportBackup() throws -> Data {
        try backup(readable: true)
    }
    /// The same without the line breaks for people: what is kept to go back to stays small.
    func compactBackup() throws -> Data { try backup(readable: false) }
    /// More rules than anybody reads one by one are written with their lists as text: 150,000 names are 3 MB that way and not 45.
    private func backup(readable: Bool) throws -> Data {
        try requireCompleteForBackup()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.userInfo[RuleList.compactForm] = !readable || rules.count > 5_000
        if readable { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return try encoder.encode(snapshot())
    }
    /// - Parameter chosenFile: the person picked the file. Its settings are taken, but not the text the DNS proxy runs with: this Mac writes
    ///   that from the DNS settings, and no page shows it.
    /// - Returns: what to tell the person about rules of other user numbers.
    @discardableResult public func importBackup(_ data: Data, chosenFile: Bool = false, hasAccount: (UInt32) -> Bool = { getpwuid($0) != nil })
        throws -> [String]
    {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try guardEditing()
        try requireCompleteForReplacement()
        let state = try decoder.decode(PersistedState.self, from: data)
        do { try state.configuration.validate() } catch { throw StoreError.invalid(errorText(error)) }
        var incoming = state.configuration.policy
        var notes = state.groupMetadata
        var aboutOwners: [String] = []
        if chosenFile {
            let owned = incoming.rules.individual.compactMap(\.userID).map { ($0, 1) }
            // Such a file does not say who made it, so only a number that has no account here can be this person's earlier one.
            let owners = FileOwners(ruleCounts: Dictionary(owned, uniquingKeysWith: +), me: getuid()) { !hasAccount($0) }
            owners.adopt(&incoming.rules, as: getuid())
            aboutOwners = owners.notes
        }
        // As in a restore, an online list stays when the file lacks it, and its address is not forgotten. Going back keeps one added since.
        incoming = keepingOnlineLists(in: incoming, profiles: state.configuration.profiles)
        notes = completed(notes, for: incoming.groups ?? [])
        // What was kept from here has to fit what the file holds, or the service refuses all of it later.
        do { try Configuration(policy: incoming, profiles: state.configuration.profiles).validate() } catch {
            throw StoreError.invalid(errorText(error))
        }
        policy = incoming
        policy.filterEnabled = nil
        profiles = state.configuration.profiles
        ruleMetadata = state.ruleMetadata
        groupMetadata = notes
        activeProfileID = state.activeProfileID
        settings = chosenFile ? settings.taking(state.settings, protectedToo: true) : state.settings.keepingProgramAccess(of: settings)
        emit([.replaceConfiguration(configuration)])
        persist()
        onReplaced()
        return aboutOwners
    }
    /// The notes a file has on `groups`, with what the app knows here where it has none. Only a list that the service fetches has an address: another
    /// one would offer an update that never comes, and could not be added from the web again.
    private func completed(_ carried: [String: GroupMetadata], for groups: [RuleGroup]) -> [String: GroupMetadata] {
        let online = onlineLists
        var notes = carried
        for group in groups {
            let here = described(group)
            var note = notes[group.id] ?? here
            if let url = here.subscriptionURL, note.subscriptionURL == nil { (note.kind, note.subscriptionURL) = (.subscribed, url) }
            if isRemote, online[group.id] == nil, note.subscriptionURL != nil {
                (note.kind, note.subscriptionURL) = (group.isBlocklist ? .imported : .local, nil)
            }
            notes[group.id] = note
        }
        return notes
    }
    /// A copy that lacks a list would empty it when it is loaded.
    func requireCompleteForBackup() throws {
        if link?.holdsPartialBlocklists == true {
            throw BackupError.refused(tr("The service sent only part of its blocklists, so a complete backup cannot be made from here."))
        }
        if link?.pausedLists.isEmpty == false { throw BackupError.refused(Self.pausedListsMessage) }
    }
    static var pausedListsMessage: String {
        tr("Some blocklists are off until you update them or restart the Mac. A complete backup cannot be made before that.")
    }
    func requireCompleteForReplacement() throws {
        if link?.holdsPartialBlocklists == true {
            throw StoreError.invalid(tr("The service sent only part of its blocklists, so the whole configuration cannot be replaced from here."))
        }
    }
}
