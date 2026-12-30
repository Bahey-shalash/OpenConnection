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
        emit([.upsertProfile(profile)])
    }
    /// Whether deleting the profile leaves something to decide: what becomes of its rules.
    func hasRules(inProfile id: String) -> Bool { policy.rules.contains { $0.profileID == id } }
    public func deleteProfile(_ id: String, deleteRules: Bool) throws {
        try guardEditing()
        var candidate = policy
        let members = candidate.rules.filter { $0.profileID == id }.map(\.id)
        if deleteRules {
            candidate.rules.removeAll { $0.profileID == id }
        } else {
            for i in candidate.rules.indices where candidate.rules[i].profileID == id {
                candidate.rules[i].profileID = nil
                candidate.rules[i].enabled = false
            }
        }
        try commit(candidate, profiles: profiles.filter { $0.id != id })
        if deleteRules { for m in members { ruleMetadata.removeValue(forKey: m) } } else { approveNot(members) }
        emit((deleteRules ? members.map { .deleteRule(id: $0) } : members.compactMap { m in rule(m).map { .upsertRule($0) } }) + [.deleteProfile(id: id)])
        if activeProfileID == id { activeProfileID = nil }
        persist()
    }

    // MARK: whole-policy operations
    public func replace(with policy: Policy, profiles: [Profile] = [], groupNames: [String: String] = [:]) throws {
        try guardEditing()
        try requireCompleteForReplacement()
        try commit(policy, profiles: profiles)
        ruleMetadata = Dictionary(uniqueKeysWithValues: policy.rules.map { ($0.id, RuleMetadata(createdAt: now)) })
        for g in policy.groups ?? [] where groupMetadata[g.id] == nil { groupMetadata[g.id] = GroupMetadata(name: groupNames[g.id] ?? g.id) }
        emit([.replaceConfiguration(configuration)])
        persist()
        onReplaced()
    }
    public func exportBackup() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot())
    }
    public func importBackup(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try guardEditing()
        try requireCompleteForReplacement()
        let state = try decoder.decode(PersistedState.self, from: data)
        do { try state.configuration.validate() } catch { throw StoreError.invalid(errorText(error)) }
        policy = state.configuration.policy
        profiles = state.configuration.profiles
        ruleMetadata = state.ruleMetadata
        groupMetadata = state.groupMetadata
        activeProfileID = state.activeProfileID
        settings = state.settings.keepingProgramAccess(of: settings)
        emit([.replaceConfiguration(configuration)])
        persist()
        onReplaced()
    }
    func requireCompleteForReplacement() throws {
        if link?.holdsPartialBlocklists == true {
            throw StoreError.invalid(tr("The service sent only part of its blocklists, so the whole configuration cannot be replaced from here."))
        }
    }
}
