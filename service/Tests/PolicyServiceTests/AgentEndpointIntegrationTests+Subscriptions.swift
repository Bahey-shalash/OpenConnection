import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// The subscription calls, which reach the host's manager.
extension AgentEndpointIntegrationTests {
    @Test("subscription calls reach the host manager and are writes for administrators")
    func subscriptionRPCsReachTheHostManagerAndAreWritesForAdministrators() async throws {
        let fake = FakeSubscriptions()
        let h = try await ServiceHarness.make(subscriptions: fake)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let none = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        #expect(none.isEmpty)
        let descriptor = SubscriptionDescriptor(
            id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)
        let add = try WireCoding.encoder.encode(descriptor)
        let added = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.addSubscription(payload: add, withReply: $1) }
        #expect(added.descriptor == descriptor)
        #expect(added.phase == .neverUpdated)
        await expectFailure(.invalid("Duplicate online list id")) { _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) } }
        let insecure = try WireCoding.encoder.encode(SubscriptionDescriptor(id: "x", url: "http://lists.example.com/x", kind: .blocklist, groupID: "g"))
        await expectFailure(.invalid("Online list addresses must use HTTPS")) {
            _ = try await h.agentCall(agent) { $0.addSubscription(payload: insecure, withReply: $1) }
        }
        let off = try WireCoding.encoder.encode(SubscriptionActivation(id: "ads", active: false))
        let disabled = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.setSubscriptionActive(payload: off, withReply: $1) }
        #expect(disabled.phase == .disabled)
        #expect(!disabled.descriptor.active)
        let monthly = try WireCoding.encoder.encode(SubscriptionScheduleChange(id: "ads", updateIntervalSeconds: 2_592_000))
        let scheduled = try await h.agentDecode(SubscriptionInfo.self, agent) { $0.setSubscriptionSchedule?(payload: monthly, withReply: $1) }
        #expect(scheduled.descriptor.updateIntervalSeconds == 2_592_000)
        let update = try WireCoding.encoder.encode(SubscriptionUpdateRequest(id: "ads", force: true))
        let updated = try await h.agentDecode(SubscriptionUpdateResult.self, agent) { $0.updateSubscription(payload: update, withReply: $1) }
        #expect(updated.outcome == .updated)
        #expect(updated.applied)
        #expect(updated.info.ruleCount == 3)
        #expect(updated.info.lastSuccess != nil)
        let calls = await fake.updates
        #expect(calls.map(\.0) == ["ads"])
        #expect(calls.map(\.1) == [true])
        let remove = try WireCoding.encoder.encode(SubscriptionRemoval(id: "ads", deleteRules: true))
        _ = try await h.agentDecode(ConfigurationRevisions.self, agent) { $0.removeSubscription(payload: remove, withReply: $1) }
        let gone = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        #expect(gone.isEmpty)
        await expectFailure(.invalid("Unknown online list")) { _ = try await h.agentCall(agent) { $0.updateSubscription(payload: update, withReply: $1) } }
        await h.shutdown()
    }

    @Test("subscription writes need an administrator or global editing and a host manager")
    func subscriptionWritesNeedAnAdministratorOrGlobalEditingAndAHostManager() async throws {
        let h = try await ServiceHarness.make(writers: [me &+ 1], subscriptions: FakeSubscriptions())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let add = try WireCoding.encoder.encode(
            SubscriptionDescriptor(id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "g"))
        // Reading is open to the pinned agent; writing is not.
        _ = try await h.agentDecode([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        await expectFailure(.unauthorized) { _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) } }
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: current.revision, data: Data(#"{"schema":1,"settings":{"security":{"allowGlobalRuleEditing":true}}}"#.utf8)))
        _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) }
        await h.shutdown()
        // A host without a scheduler answers unavailable.
        let bare = try await ServiceHarness.make()
        let connection = bare.connectAgent()
        await expectFailure(.unavailable) { _ = try await bare.agentCall(connection) { $0.subscriptions(withReply: $1) } }
        await bare.shutdown()
    }
}
