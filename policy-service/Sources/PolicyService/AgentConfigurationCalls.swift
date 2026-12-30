import Foundation
import PolicyCore
import PolicyWire

/// The agent calls that read and change the configuration, the settings, the active profile and the network state, and re-encrypt
/// the stores (SRP-SVC-04). The configuration service authorizes each change itself, under its lock.
struct AgentConfigurationCalls: Sendable {
    let authority: AgentAuthority
    var service: ConfigurationService { get throws { try available(authority.configuration) } }

    func revisions() async throws -> Data { try AgentPayload.encode(await service.revisions()) }
    func configuration(includeBlocklistRules: Bool) async throws -> Data {
        try AgentPayload.encode(await service.snapshot(includeBlocklistRules: includeBlocklistRules, for: authority.principal.userID))
    }
    func blocklistEntries(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(BlocklistEntriesRequest.self, payload)
        guard request.start >= 0 else { throw ServiceReplyError.invalid("Malformed request") }
        let rules = try await service.rules(at: request.revision)
        var limit = BlocklistEntriesPage.maximumEntries
        while true {
            let page = BlocklistEntriesPage(runs: rules.runs(inGroup: request.groupID, skipping: request.start, limit: limit))
            let data = try WireCoding.compactEncoder.encode(page)
            // Entries with long names or notes: fewer of them.
            if data.count <= BlocklistEntriesPage.maximumBytes || page.count <= 1 { return data }
            limit = page.count / 2
        }
    }
    func update(_ payload: Data) async throws -> Data {
        let change = try AgentPayload.decode(ConfigurationChange.self, payload)
        return try AgentPayload.encode(try await service.apply(change, as: authority.actor))
    }
    func propose(_ payload: Data) async throws -> Data {
        let proposal = try AgentPayload.decode(RuleProposal.self, payload)
        return try AgentPayload.encode(try await service.propose(proposal, as: authority.actor))
    }
    func settings() async throws -> Data {
        var snapshot = try await service.settings()
        snapshot.callerIsWriter = authority.actor.isAdministrator
        return try AgentPayload.encode(snapshot)
    }
    func updateSettings(_ payload: Data) async throws -> Data {
        let change = try AgentPayload.decode(SettingsChange.self, payload)
        let service = try service
        _ = try await service.updateSettings(change, as: authority.actor)
        return try AgentPayload.encode(await service.revisions())
    }
    func activeProfile() async throws -> Data { try AgentPayload.encode(await service.activeProfileState(for: authority.principal.userID)) }
    func setActiveProfile(_ payload: Data) async throws -> Data {
        let change = try AgentPayload.decode(ActiveProfileChange.self, payload)
        let service = try service
        return try AgentPayload.encode(
            change.releases == true
                ? try await service.releaseActiveProfile(as: authority.actor) : try await service.setActiveProfile(change.profileID, as: authority.actor))
    }
    func setFocus(_ payload: Data) async throws -> Data {
        let change = try AgentPayload.decode(FocusChange.self, payload)
        return try AgentPayload.encode(try await service.setFocus(change, as: authority.actor))
    }
    func focusStatus() async throws -> Data { try AgentPayload.encode(await service.focusStatus(of: authority.principal.userID)) }
    func networkStatus() async throws -> Data { try AgentPayload.encode(await service.networkStatus()) }
    func filterVerification() throws -> Data { try AgentPayload.encode(try service.filterVerifier.status()) }
    func recrypt(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(RecryptRequest.self, payload)
        return try AgentPayload.encode(try await service.recrypt(request, as: authority.actor))
    }
}

/// The agent calls that inspect and change the service's log levels and read its record of program access (SRP-SVC-04): a writer and the
/// origin gate.
struct AgentAdministrationCalls: Sendable {
    let authority: AgentAuthority
    let removal: DataRemovalOrder?

    func logCategories() async throws -> Data {
        try await authority.authorize(.logCategories)
        return try AgentPayload.encode(ServiceLog.shared.categories())
    }
    func setLogCategory(_ payload: Data) async throws -> Data {
        try await authority.authorize(.setLogCategory)
        let change = try AgentPayload.decode(LogCategoryChange.self, payload)
        let state = try ServiceLog.shared.apply(change)
        Log.notice(.ipc, "Log category changed", detail: "\(change.name)=\(change.level.rawValue)")
        return try AgentPayload.encode(state)
    }
    func programAccessLog() async throws -> Data {
        let log = try available(authority.accessLog)
        try await authority.authorize(.programAccessLog)
        return try AgentPayload.encode(log.entries)
    }
    /// Only takes the order: the host deletes the data once it has stopped (`InstalledData`).
    func setErasesOnRemoval(_ erases: Bool) async throws -> Data {
        let removal = try available(removal)
        try await authority.authorize(.setErasesOnRemoval)
        if erases { removal.give() } else { removal.takeBack() }
        Log.notice(.config, erases ? "The data goes with the service when it is removed" : "The data stays when the service is removed")
        return try AgentPayload.encode(RemovalNotice(seconds: erases ? DataRemovalOrder.lasts : 0))
    }
}
