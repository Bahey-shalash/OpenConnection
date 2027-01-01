import Foundation
import PolicyCore
import PolicyWire

/// The agent calls on the monitor's data (SRP-SVC-04): traffic statistics, the world map, rule usage, the connection history and
/// hiding connections, all from the one statistics store. A caller sees its own rows, an administrator those of
/// the system accounts too (`AgentAuthority.seesSystemAccounts`), and other users' only through `AgentAuthority.mayShowOthers`.
struct AgentTrafficCalls: Sendable {
    let authority: AgentAuthority
    let traffic: TrafficStatsHub?
    let coordinator: PolicyCoordinator
    let dns: DNSTelemetryHub?
    private var viewer: UInt32 { authority.principal.userID }
    private var system: Bool { authority.seesSystemAccounts }

    func top(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficTopQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).top(userID: viewer, includeOtherUsers: others, systemAccounts: system, query))
    }
    func series(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficSeriesQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).series(userID: viewer, includeOtherUsers: others, systemAccounts: system, query))
    }
    func connections(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficConnectionsQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).connections(viewer: viewer, includeOtherUsers: others, systemAccounts: system, query))
    }
    func overview() async throws -> Data {
        var overview = try await available(traffic).overview(userID: viewer, systemAccounts: system)
        overview.seenPrograms = await coordinator.seenRevision
        return try AgentPayload.encode(overview)
    }
    func ruleUsage() async throws -> Data {
        let hub = try available(traffic)
        // Every user's counts under the same rule as other users' connections (SRP-SVC-06).
        return try AgentPayload.encode(try await hub.ruleUsage(userID: await authority.mayShowOthers(true) ? nil : viewer, systemAccounts: system))
    }
    func status() async throws -> Data { try AgentPayload.encode(await available(traffic).status()) }
    func geoSummary(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficGeoSummaryQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).geoSummary(viewer: viewer, includeOtherUsers: others, systemAccounts: system, query))
    }
    func destinations(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficDestinationsQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).destinations(viewer: viewer, includeOtherUsers: others, systemAccounts: system, query))
    }
    func newActivity(_ payload: Data) async throws -> Data {
        let hub = try available(traffic)
        return try AgentPayload.encode(
            try await hub.newActivity(viewer: viewer, systemAccounts: system, try AgentPayload.decode(TrafficNewActivityQuery.self, payload)))
    }
    func seenPrograms(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(SeenProgramsQuery.self, payload)
        return try AgentPayload.encode(await coordinator.seenPrograms(query, for: viewer, systemAccounts: system))
    }
    /// Erases the recorded history of every user: a writer's call, checked here because the hub knows nothing of callers. The names looked up
    /// go too, the DNS log and the aliases kept for `explain`, and so does the list of programs seen. `NameConfirmations` stays: macOS
    /// answers from its own cache for up to a day, so without it the rules for a site would miss its connections until the next lookup.
    func eraseHistory(_ payload: Data) async throws -> Data {
        let hub = try available(traffic)
        try await authority.authorize(.eraseHistory)
        let result = try await hub.eraseHistory(try AgentPayload.decode(EraseHistoryRequest.self, payload))
        dns?.clear()
        await coordinator.forgetWhatWasSeen()
        return try AgentPayload.encode(result)
    }
    /// Keeps the restored statistics: a writer's call, checked here because the hub knows nothing of callers.
    func acceptRollback() async throws -> Data {
        let hub = try available(traffic)
        try await authority.authorize(.acceptStatisticsRollback)
        try await hub.acceptRollback()
        return try AgentPayload.encode(await hub.status())
    }
    /// Hides connections the caller sees as its own (another person's never). One store keeps them, so both counts of the reply are its count.
    func hideConnections(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(HideRequest.self, payload)
        guard request.flowIDs.count <= 10_000, request.flowIDs.allSatisfy(HideRequest.isRowID) else {
            throw ServiceReplyError.invalid("Flow IDs must be canonical UUIDs")
        }
        let hidden = try await available(traffic).hide(userID: viewer, systemAccounts: system, flowIDs: request.flowIDs)
        return try AgentPayload.encode(HideResult(hiddenInTraffic: hidden, hiddenInHistory: hidden))
    }

    // MARK: legacy calls (plain-text errors, kept as they are on the wire)

    /// The caller's connection history, in the reply shape of the retired history store.
    func historySnapshot() async throws -> Data {
        try AgentPayload.encode(try await available(traffic).historySnapshot(userID: viewer, systemAccounts: system))
    }
    /// Hides one connection; true when the store knew it.
    func hide(flowID: String) async -> Bool {
        guard let traffic else { return false }
        // This old reply has no room for a reason, so the log keeps it.
        do { return try await traffic.hide(userID: viewer, systemAccounts: system, flowIDs: [flowID]) > 0 } catch {
            Log.error(.statistics, "A connection could not be hidden", detail: "\(error)")
            return false
        }
    }
}
