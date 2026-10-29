import ConnectionHistory
import Foundation
import PolicyCore
import PolicyWire

/// The agent calls on the monitor's data (SRP-SVC-04): traffic statistics, the world map, rule usage, the connection history and
/// hiding connections. A caller sees its own rows; other users' only through `AgentAuthority.mayShowOthers`.
struct AgentTrafficCalls: Sendable {
    let authority: AgentAuthority
    let traffic: TrafficStatsHub?
    let history: ConnectionHistoryStore?
    private var viewer: UInt32 { authority.principal.userID }

    func top(_ payload: Data) async throws -> Data {
        let hub = try available(traffic)
        return try AgentPayload.encode(try await hub.top(userID: viewer, try AgentPayload.decode(TrafficTopQuery.self, payload)))
    }
    func series(_ payload: Data) async throws -> Data {
        let hub = try available(traffic)
        return try AgentPayload.encode(try await hub.series(userID: viewer, try AgentPayload.decode(TrafficSeriesQuery.self, payload)))
    }
    func connections(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficConnectionsQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).connections(viewer: viewer, includeOtherUsers: others, query))
    }
    func overview() async throws -> Data { try AgentPayload.encode(try await available(traffic).overview(userID: viewer)) }
    func ruleUsage() async throws -> Data {
        let hub = try available(traffic)
        // Every user's counts under the same rule as other users' connections (SRP-SVC-06).
        return try AgentPayload.encode(try await hub.ruleUsage(userID: await authority.mayShowOthers(true) ? nil : viewer))
    }
    func status() async throws -> Data { try AgentPayload.encode(await available(traffic).status()) }
    func geoSummary(_ payload: Data) async throws -> Data {
        let query = try AgentPayload.decode(TrafficGeoSummaryQuery.self, payload)
        let others = await authority.mayShowOthers(query.includeOtherUsers)
        return try AgentPayload.encode(try await available(traffic).geoSummary(viewer: viewer, includeOtherUsers: others, query))
    }
    /// Hides the caller's connections in the statistics and the history, wherever each is known.
    func hideConnections(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(HideRequest.self, payload)
        guard request.flowIDs.count <= 10_000, request.flowIDs.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }) else {
            throw ServiceReplyError.invalid("Flow IDs must be canonical UUIDs")
        }
        var inTraffic = 0
        var inHistory = 0
        if let traffic { inTraffic = try await traffic.hide(userID: viewer, flowIDs: request.flowIDs) }
        if let history { for id in request.flowIDs { if (try? await history.hide(flowID: id, userID: viewer)) != nil { inHistory += 1 } } }
        return try AgentPayload.encode(HideResult(hiddenInTraffic: inTraffic, hiddenInHistory: inHistory))
    }

    // MARK: legacy calls (plain-text errors, kept as they are on the wire)

    /// The caller's connection history. The caller has checked that a history store exists.
    func historySnapshot() async throws -> Data { try AgentPayload.encode(await available(history).snapshot(viewerUID: viewer)) }
    /// Hides one connection; true when the history or the statistics knew it.
    func hide(flowID: String) async -> Bool {
        var hidden = false
        if let history { hidden = (try? await history.hide(flowID: flowID, userID: viewer)) != nil }
        if let traffic, ((try? await traffic.hide(userID: viewer, flowIDs: [flowID])) ?? 0) > 0 { hidden = true }
        return hidden
    }
}
