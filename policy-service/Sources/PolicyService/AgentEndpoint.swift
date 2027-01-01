import Foundation
import PolicyCore
import PolicyWire

/// Per-connection object of the agent role. It exposes no flow injection, and no history or prompts of other users. It checks
/// each message against the connection, admits it through the shutdown gate, bounds its payload, and hands it to the capability
/// handler that owns the call (SRP-SVC-04); every handler acts with the connection's one `AgentAuthority`.
final class AgentEndpoint: NSObject, AgentRPC, Sendable {
    typealias Reply = @Sendable (Data?, String?) -> Void
    let binding: ConnectionBinding
    let operations = ListenerOperationGate()
    let pushes: AgentPushSubscriptions
    private let authority: AgentAuthority
    private let configurationCalls: AgentConfigurationCalls
    private let promptCalls: AgentPromptCalls
    private let trafficCalls: AgentTrafficCalls
    private let subscriptionCalls: AgentSubscriptionCalls
    private let pushCalls: AgentPushCalls
    private let administrationCalls: AgentAdministrationCalls
    private let explainCalls: AgentExplainCalls

    init(
        binding: ConnectionBinding, authority: AgentAuthority, coordinator: PolicyCoordinator, traffic: TrafficStatsHub?,
        subscriptions: (any SubscriptionManaging)?, pushes: AgentPushSubscriptions, removal: DataRemovalOrder? = nil
    ) {
        self.binding = binding
        self.pushes = pushes
        self.authority = authority
        configurationCalls = AgentConfigurationCalls(authority: authority)
        promptCalls = AgentPromptCalls(authority: authority, coordinator: coordinator)
        trafficCalls = AgentTrafficCalls(authority: authority, traffic: traffic, coordinator: coordinator, dns: pushes.dns)
        subscriptionCalls = AgentSubscriptionCalls(authority: authority, manager: subscriptions)
        pushCalls = AgentPushCalls(authority: authority, subscriptions: pushes)
        administrationCalls = AgentAdministrationCalls(authority: authority, removal: removal)
        explainCalls = AgentExplainCalls(authority: authority, coordinator: coordinator)
    }

    /// Common shape of the new RPCs: connection check, shutdown gate, payload bound, origin gate, then work.
    private func run(_ operation: AgentOperation, _ reply: @escaping Reply, payload: Data? = nil, _ body: @escaping @Sendable () async throws -> Data) {
        guard binding.holdsForCurrentMessage(), operations.begin() else {
            Log.notice(.ipc, "Agent request refused: connection context changed or service stopping")
            reply(nil, ServiceReplyError.unauthorized.wire)
            return
        }
        guard (payload?.count ?? 0) <= ConfigurationWire.maximumRequestBytes else {
            operations.end()
            reply(nil, ServiceReplyError.invalid("Payload too large").wire)
            return
        }
        Task { [authority] in
            defer { operations.end() }
            do { reply(try await authority.admitted(operation, payload: payload, body), nil) } catch {
                let wire = ServiceReplyError.wire(for: error)
                Log.info(.ipc, "Agent request \(operation.rawValue) failed: \(wire.split(separator: ":").first.map(String.init) ?? "error")")
                reply(nil, wire)
            }
        }
    }

    // MARK: configuration, settings, profile and network

    func configurationRevisions(withReply reply: @escaping Reply) {
        run(.configurationRevisions, reply) { [configurationCalls] in try await configurationCalls.revisions() }
    }
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping Reply) {
        run(.configuration, reply) { [configurationCalls] in try await configurationCalls.configuration(includeBlocklistRules: includeBlocklistRules) }
    }
    func blocklistEntries(payload: Data, withReply reply: @escaping Reply) {
        run(.blocklistEntries, reply, payload: payload) { [configurationCalls] in try await configurationCalls.blocklistEntries(payload) }
    }
    func updateConfiguration(payload: Data, withReply reply: @escaping Reply) {
        run(.updateConfiguration, reply, payload: payload) { [configurationCalls] in try await configurationCalls.update(payload) }
    }
    func settings(withReply reply: @escaping Reply) { run(.settings, reply) { [configurationCalls] in try await configurationCalls.settings() } }
    func updateSettings(payload: Data, withReply reply: @escaping Reply) {
        run(.updateSettings, reply, payload: payload) { [configurationCalls] in try await configurationCalls.updateSettings(payload) }
    }
    func activeProfile(withReply reply: @escaping Reply) { run(.activeProfile, reply) { [configurationCalls] in try await configurationCalls.activeProfile() } }
    func setActiveProfile(payload: Data, withReply reply: @escaping Reply) {
        run(.setActiveProfile, reply, payload: payload) { [configurationCalls] in try await configurationCalls.setActiveProfile(payload) }
    }
    func networkStatus(withReply reply: @escaping Reply) { run(.networkStatus, reply) { [configurationCalls] in try await configurationCalls.networkStatus() } }
    func filterVerification(withReply reply: @escaping Reply) {
        run(.filterVerification, reply) { [configurationCalls] in try configurationCalls.filterVerification() }
    }
    func recryptConfiguration(payload: Data, withReply reply: @escaping Reply) {
        run(.recryptConfiguration, reply, payload: payload) { [configurationCalls] in try await configurationCalls.recrypt(payload) }
    }

    func explain(payload: Data, withReply reply: @escaping Reply) {
        run(.explain, reply, payload: payload) { [explainCalls] in try await explainCalls.explain(payload) }
    }
    func proposeRule(payload: Data, withReply reply: @escaping Reply) {
        run(.proposeRule, reply, payload: payload) { [configurationCalls] in try await configurationCalls.propose(payload) }
    }

    // MARK: prompts and application changes

    func respondWithRule(payload: Data, withReply reply: @escaping Reply) {
        run(.respondWithRule, reply, payload: payload) { [promptCalls] in try await promptCalls.respondWithRule(payload) }
    }
    func cancelPrompt(payload: Data, withReply reply: @escaping Reply) {
        run(.cancelPrompt, reply, payload: payload) { [promptCalls] in try await promptCalls.cancel(payload) }
    }
    func cancelTerminatedPrompts(withReply reply: @escaping Reply) {
        run(.cancelTerminatedPrompts, reply) { [promptCalls] in try await promptCalls.cancelTerminated() }
    }
    func codeRequirements(withReply reply: @escaping Reply) { run(.codeRequirements, reply) { [promptCalls] in try await promptCalls.codeRequirements() } }
    func resolveIdentityChange(payload: Data, withReply reply: @escaping Reply) {
        run(.resolveIdentityChange, reply, payload: payload) { [promptCalls] in try await promptCalls.resolveIdentityChange(payload) }
    }
    func removeCodeRequirement(payload: Data, withReply reply: @escaping Reply) {
        run(.removeCodeRequirement, reply, payload: payload) { [promptCalls] in try await promptCalls.removeCodeRequirement(payload) }
    }

    // MARK: traffic, world map and hiding

    func trafficTop(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficTop, reply, payload: payload) { [trafficCalls] in try await trafficCalls.top(payload) }
    }
    func trafficSeries(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficSeries, reply, payload: payload) { [trafficCalls] in try await trafficCalls.series(payload) }
    }
    func trafficConnections(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficConnections, reply, payload: payload) { [trafficCalls] in try await trafficCalls.connections(payload) }
    }
    func trafficOverview(withReply reply: @escaping Reply) { run(.trafficOverview, reply) { [trafficCalls] in try await trafficCalls.overview() } }
    func ruleUsage(withReply reply: @escaping Reply) { run(.ruleUsage, reply) { [trafficCalls] in try await trafficCalls.ruleUsage() } }
    func hideConnections(payload: Data, withReply reply: @escaping Reply) {
        run(.hideConnections, reply, payload: payload) { [trafficCalls] in try await trafficCalls.hideConnections(payload) }
    }
    func trafficStatus(withReply reply: @escaping Reply) { run(.trafficStatus, reply) { [trafficCalls] in try await trafficCalls.status() } }
    func trafficGeoSummary(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficGeoSummary, reply, payload: payload) { [trafficCalls] in try await trafficCalls.geoSummary(payload) }
    }
    func trafficDestinations(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficDestinations, reply, payload: payload) { [trafficCalls] in try await trafficCalls.destinations(payload) }
    }
    func trafficNewActivity(payload: Data, withReply reply: @escaping Reply) {
        run(.trafficNewActivity, reply, payload: payload) { [trafficCalls] in try await trafficCalls.newActivity(payload) }
    }
    func seenPrograms(payload: Data, withReply reply: @escaping Reply) {
        run(.seenPrograms, reply, payload: payload) { [trafficCalls] in try await trafficCalls.seenPrograms(payload) }
    }
    func eraseHistory(payload: Data, withReply reply: @escaping Reply) {
        run(.eraseHistory, reply, payload: payload) { [trafficCalls] in try await trafficCalls.eraseHistory(payload) }
    }

    func acceptStatisticsRollback(withReply reply: @escaping Reply) {
        run(.acceptStatisticsRollback, reply) { [trafficCalls] in try await trafficCalls.acceptRollback() }
    }

    // MARK: subscriptions

    func subscriptionStoreStatus(withReply reply: @escaping Reply) {
        run(.subscriptionStoreStatus, reply) { [subscriptionCalls] in try await subscriptionCalls.storeStatus() }
    }
    func subscriptions(withReply reply: @escaping Reply) { run(.subscriptions, reply) { [subscriptionCalls] in try await subscriptionCalls.list() } }
    func addSubscription(payload: Data, withReply reply: @escaping Reply) {
        run(.addSubscription, reply, payload: payload) { [subscriptionCalls] in try await subscriptionCalls.add(payload) }
    }
    func removeSubscription(payload: Data, withReply reply: @escaping Reply) {
        run(.removeSubscription, reply, payload: payload) { [subscriptionCalls] in try await subscriptionCalls.remove(payload) }
    }
    func setSubscriptionActive(payload: Data, withReply reply: @escaping Reply) {
        run(.setSubscriptionActive, reply, payload: payload) { [subscriptionCalls] in try await subscriptionCalls.setActive(payload) }
    }
    func setSubscriptionSchedule(payload: Data, withReply reply: @escaping Reply) {
        run(.setSubscriptionSchedule, reply, payload: payload) { [subscriptionCalls] in try await subscriptionCalls.setSchedule(payload) }
    }
    func updateSubscription(payload: Data, withReply reply: @escaping Reply) {
        run(.updateSubscription, reply, payload: payload) { [subscriptionCalls] in try await subscriptionCalls.update(payload) }
    }

    // MARK: pushes and the DNS dashboard

    func subscribeToChanges(withReply reply: @escaping Reply) { run(.subscribeToChanges, reply) { [pushCalls] in try await pushCalls.subscribeToChanges() } }
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage() else { return reply(false) }
        pushes.unsubscribeFromChanges()
        reply(true)
    }
    func dnsMetrics(withReply reply: @escaping Reply) { run(.dnsMetrics, reply) { [pushCalls] in try await pushCalls.dnsMetrics() } }
    func dnsLog(payload: Data, limit: Int, withReply reply: @escaping Reply) {
        run(.dnsLog, reply, payload: payload) { [pushCalls] in try await pushCalls.dnsLog(payload, limit: limit) }
    }
    func subscribeToDNS(payload: Data, withReply reply: @escaping Reply) {
        run(.subscribeToDNS, reply, payload: payload) { [pushCalls] in try await pushCalls.subscribeToDNS(payload) }
    }
    func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage() else { return reply(false) }
        pushes.unsubscribeFromDNS()
        reply(true)
    }

    // MARK: administration

    func logCategories(withReply reply: @escaping Reply) {
        run(.logCategories, reply) { [administrationCalls] in try await administrationCalls.logCategories() }
    }
    func setLogCategory(payload: Data, withReply reply: @escaping Reply) {
        run(.setLogCategory, reply, payload: payload) { [administrationCalls] in try await administrationCalls.setLogCategory(payload) }
    }
    func programAccessLog(withReply reply: @escaping Reply) {
        run(.programAccessLog, reply) { [administrationCalls] in try await administrationCalls.programAccessLog() }
    }
    func setFocus(payload: Data, withReply reply: @escaping Reply) {
        run(.setFocus, reply, payload: payload) { [configurationCalls] in try await configurationCalls.setFocus(payload) }
    }
    func focusStatus(withReply reply: @escaping Reply) { run(.focusStatus, reply) { [configurationCalls] in try await configurationCalls.focusStatus() } }
    func takeHeldQuestions(withReply reply: @escaping Reply) { run(.takeHeldQuestions, reply) { [promptCalls] in try await promptCalls.takeHeld() } }
    func setErasesOnRemoval(_ erases: Bool, withReply reply: @escaping Reply) {
        run(.setErasesOnRemoval, reply) { [administrationCalls] in try await administrationCalls.setErasesOnRemoval(erases) }
    }

    // MARK: legacy calls: their own refusal strings, kept as they are on the wire

    /// The origin gate refuses with `unauthorized`, as for every other call.
    private static let refusal = ServiceReplyError.unauthorized.wire

    /// "History unavailable" without a statistics store or while it is unusable, "History read failed" for any other failure.
    func history(withReply reply: @escaping Reply) {
        guard binding.holdsForCurrentMessage(), trafficCalls.traffic != nil, operations.begin() else { return reply(nil, "History unavailable") }
        Task { [trafficCalls, authority] in
            defer { operations.end() }
            do { reply(try await authority.admitted(.history) { try await trafficCalls.historySnapshot() }, nil) } catch ServiceError.unauthorized {
                reply(nil, Self.refusal)
            } catch ServiceError.statisticsUnavailable { reply(nil, "History unavailable") } catch { reply(nil, "History read failed") }
        }
    }
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        guard binding.holdsForCurrentMessage(), trafficCalls.traffic != nil, HideRequest.isRowID(flowID), operations.begin() else {
            return reply(false)
        }
        Task { [trafficCalls, authority] in
            defer { operations.end() }
            let hidden = try? await authority.admitted(.hide) { Data([await trafficCalls.hide(flowID: flowID) ? 1 : 0]) }
            reply(hidden == Data([1]))
        }
    }
    func prompts(withReply reply: @escaping Reply) {
        guard binding.holdsForCurrentMessage(), operations.begin() else { return reply(nil, "Unauthorized peer context") }
        Task { [promptCalls, authority] in
            defer { operations.end() }
            do { reply(try await authority.admitted(.prompts) { try await promptCalls.outstanding() }, nil) } catch ServiceError.unauthorized {
                reply(nil, Self.refusal)
            } catch { reply(nil, "Response encoding failed") }
        }
    }
    func respond(token: String, action: String, withReply reply: @escaping Reply) {
        guard binding.holdsForCurrentMessage() else { return reply(nil, "Unauthorized peer context") }
        guard let token = UUID(uuidString: token), let action = Action(rawValue: action), action != .ask, operations.begin() else {
            return reply(nil, "Invalid response")
        }
        Task { [promptCalls, authority] in
            defer { operations.end() }
            do {
                reply(try await authority.admitted(.respond) { try await promptCalls.respond(token: token, action: action) }, nil)
            } catch { reply(nil, authority.actor.origin == .direct ? "Response rejected" : Self.refusal) }
        }
    }
}
