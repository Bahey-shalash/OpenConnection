import Foundation
import PolicyCore
import PolicyWire

/// The agent calls on rule-list subscriptions (SRP-SVC-04). Subscriptions are global rule groups, so every change needs a writer or
/// "Allow Global Rule Editing", and the origin gate, asked after the host's manager is found.
struct AgentSubscriptionCalls: Sendable {
    let authority: AgentAuthority
    let manager: (any SubscriptionManaging)?

    func list() async throws -> Data { try AgentPayload.encode(try await available(manager).list()) }
    func storeStatus() async throws -> Data { try AgentPayload.encode(try await available(manager).storeStatus()) }
    func add(_ payload: Data) async throws -> Data {
        let descriptor = try AgentPayload.decode(SubscriptionDescriptor.self, payload)
        let manager = try available(manager)
        try await authority.authorizeSubscription(descriptor.kind)
        return try AgentPayload.encode(try await manager.add(descriptor))
    }
    /// Answers the configuration revisions after the optional rule deletion.
    func remove(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(SubscriptionRemoval.self, payload)
        let manager = try available(manager)
        let service = try available(authority.configuration)
        try await authority.authorize(.removeSubscription)
        try await manager.remove(id: request.id, deleteRules: request.deleteRules)
        return try AgentPayload.encode(await service.revisions())
    }
    func setActive(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(SubscriptionActivation.self, payload)
        let manager = try available(manager)
        try await authority.authorize(.setSubscriptionActive)
        // A list of rules can allow anything in its next version, so switching one on again asks for what adding it asks for.
        if request.active, let list = try await manager.list().first(where: { $0.descriptor.id == request.id }), !list.descriptor.active {
            try await authority.authorizeSubscription(list.descriptor.kind)
        }
        return try AgentPayload.encode(try await manager.setActive(id: request.id, active: request.active))
    }
    func setSchedule(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(SubscriptionScheduleChange.self, payload)
        let manager = try available(manager)
        try await authority.authorize(.setSubscriptionSchedule)
        return try AgentPayload.encode(try await manager.setInterval(id: request.id, seconds: request.updateIntervalSeconds))
    }
    func update(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(SubscriptionUpdateRequest.self, payload)
        let manager = try available(manager)
        try await authority.authorize(.updateSubscription)
        return try AgentPayload.encode(try await manager.update(id: request.id, force: request.force))
    }
}
