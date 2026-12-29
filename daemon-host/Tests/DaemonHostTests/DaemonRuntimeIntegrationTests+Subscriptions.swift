import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SubscriptionUpdater
import Testing

@testable import DaemonHost

/// The online lists over the host's XPC, with the real scheduler.
extension DaemonRuntimeIntegrationTests {
    private func update(_ id: String, _ agent: NSXPCConnection) async throws -> SubscriptionUpdateResult {
        try await agentCall(SubscriptionUpdateResult.self, agent) { proxy, reply in
            proxy.updateSubscription(payload: try! WireCoding.encoder.encode(SubscriptionUpdateRequest(id: id)), withReply: reply)
        }
    }

    @Test("a list is managed through the host with the real scheduler")
    func listIsManagedThroughTheHostWithTheRealScheduler() async throws {
        let h = try await host()
        h.network.reset { _ in
            .init(
                status: 200, headers: ["Content-Type": "text/plain", "ETag": "\"v1\""],
                body: Data("! Title\n||ads.example.com^\n||track.example.net^\n##.banner\n".utf8))
        }
        let agent = try connect(h)
        defer { agent.invalidate() }
        let recorder = Recorder()
        let watcher = try connect(h, receiver: recorder)
        defer { watcher.invalidate() }
        _ = try await agentCall(ChangeNotification.self, watcher) { $0.subscribeToChanges(withReply: $1) }
        let empty = try await agentCall([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        #expect(empty.isEmpty)
        let descriptor = SubscriptionDescriptor(
            id: "ads", url: "https://lists.example.com/ads.txt", kind: .blocklist, groupID: "ads-group", updateIntervalSeconds: 3600)
        let added = try await agentCall(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.addSubscription(payload: try! WireCoding.encoder.encode(descriptor), withReply: reply)
        }
        #expect(added.phase == .neverUpdated)
        #expect(added.nextDue != nil)
        let sawAdd = await recorder.waitFor { $0.contains(.subscriptions) }
        #expect(sawAdd)
        // Invalid input comes back as an invalid error, nothing is stored.
        let refusal = await #expect(throws: ServiceReplyError.self, "Insecure URL accepted") {
            _ = try await agentCall(SubscriptionInfo.self, agent) { proxy, reply in
                proxy.addSubscription(
                    payload: try! WireCoding.encoder.encode(
                        SubscriptionDescriptor(id: "bad", url: "http://insecure.example/x", kind: .blocklist, groupID: "g")), withReply: reply)
            }
        }
        if case .invalid? = refusal {} else { Issue.record("\(String(describing: refusal))") }
        // The add stores the list's empty group (revision 2) and wakes the scheduler, whose own pass downloads and applies the list (revision
        // 3). An update that comes before the pass has ended joins it and reports its revision, so the test waits for the pass's last push.
        let scheduled = await recorder.waitFor {
            $0.received.contains { $0.kinds.contains(.subscriptions) && ($0.state?.revisions.revision ?? 0) >= 3 }
        }
        #expect(scheduled, "the scheduler's pass applied the new list")
        // Update now: downloads, parses, applies through the configuration store (revision 4).
        recorder.clear()
        let result = try await update("ads", agent)
        #expect(result.outcome == .updated)
        #expect(result.applied)
        #expect(result.revision == 4)
        #expect(result.info.phase == .upToDate)
        #expect(result.info.ruleCount == 2)
        #expect(result.info.lastSuccess != nil)
        #expect(result.info.lastError == nil)
        #expect(result.info.parseCounts != nil, "adblock lists report what they ignored")
        let pushed = await recorder.waitFor { $0.contains(.subscriptions) && $0.contains(.configuration) }
        #expect(pushed)
        let snapshot = await h.runtime.configuration.snapshot()
        #expect(snapshot.configuration.policy.rules.filter { $0.groupID == "ads-group" }.count == 2)
        // A failing server shows up as the status, the old rules stay.
        h.network.reset { _ in .init(status: 500) }
        let failed = try await update("ads", agent)
        #expect(failed.outcome == .failed)
        #expect(!failed.applied)
        #expect(failed.info.phase == .failing)
        #expect(failed.info.consecutiveFailures == 1)
        #expect(failed.info.lastError != nil)
        #expect(failed.info.ruleCount == 2)
        // The schedule can be changed after adding: manual means no next update.
        let manual = try await agentCall(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.setSubscriptionSchedule?(
                payload: try! WireCoding.encoder.encode(SubscriptionScheduleChange(id: "ads", updateIntervalSeconds: 0)), withReply: reply)
        }
        #expect(manual.descriptor.updateIntervalSeconds == 0)
        // Disable: the schedule skips it; enable again.
        let off = try await agentCall(SubscriptionInfo.self, agent) { proxy, reply in
            proxy.setSubscriptionActive(payload: try! WireCoding.encoder.encode(SubscriptionActivation(id: "ads", active: false)), withReply: reply)
        }
        #expect(off.phase == .disabled)
        let skipped = try await update("ads", agent)
        #expect(skipped.outcome == .skipped)
        // Remove with its rules.
        _ = try await agentCall(ConfigurationRevisions.self, agent) { proxy, reply in
            proxy.removeSubscription(payload: try! WireCoding.encoder.encode(SubscriptionRemoval(id: "ads", deleteRules: true)), withReply: reply)
        }
        let gone = try await agentCall([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        #expect(gone.isEmpty)
        let cleaned = await h.runtime.configuration.snapshot()
        #expect(cleaned.configuration.policy.rules.filter { $0.groupID == "ads-group" }.isEmpty)
        #expect(!(cleaned.configuration.policy.groups ?? []).contains { $0.id == "ads-group" })
        await #expect(throws: ServiceReplyError.invalid("Unknown online list"), "Removed subscription updated") {
            _ = try await update("ads", agent)
        }
        try await h.runtime.stop()
    }

    @Test("the list calls are unavailable when the host runs no scheduler")
    func listCallsAreUnavailableWhenTheHostRunsNoScheduler() async throws {
        let h = try await host(extra: { $0["subscriptionsEnabled"] = false })
        let agent = try connect(h)
        defer { agent.invalidate() }
        await #expect(throws: ServiceReplyError.unavailable, "Listed without a scheduler") {
            _ = try await agentCall([SubscriptionInfo].self, agent) { $0.subscriptions(withReply: $1) }
        }
        try await h.runtime.stop()
    }
}
