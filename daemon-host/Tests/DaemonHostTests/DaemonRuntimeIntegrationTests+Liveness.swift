import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import DaemonHost

/// Ended processes, and a service that is stuck, through the running host.
extension DaemonRuntimeIntegrationTests {
    @Test("the host notices ended processes and allows cancelling their prompts")
    func hostNoticesEndedProcessesAndAllowsCancellingTheirPrompts() async throws {
        let live = ScriptedLiveness()
        let h = try await host(liveness: live)
        let recorder = Recorder()
        let agent = try connect(h, receiver: recorder)
        defer { agent.invalidate() }
        _ = try await agentCall(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let session = "audit-session:\(try AuditProcessIdentity.inspectToken(token).auditSessionID)"
        var flow = Flow(
            id: "gone", process: ProcessIdentity(path: "/usr/bin/curl", instanceID: "proc-1"), userID: geteuid(), direction: .outgoing, transport: .tcp,
            remoteAddress: "198.51.100.9", remotePort: 443, timestamp: h.clock.now)
        flow.loginSessionID = session
        guard case .pending(let prompt) = try await h.runtime.policy.evaluate(flow, principal: AgentPrincipal(userID: geteuid(), sessionID: session)) else {
            Issue.record("Expected prompt")
            return
        }
        let sawNew = await recorder.waitFor { $0.received.contains { $0.kinds.contains(.prompts) && $0.state?.pendingPromptCount == 1 } }
        #expect(sawNew)
        recorder.clear()
        // The process ends; the next tick of the running host (no RPC) finds it and announces a prompt change.
        live.set("proc-1", alive: false)
        await h.runtime.settled(on: h.clock)
        h.clock.advance(1)
        let announced = await recorder.waitFor { $0.contains(.prompts) }
        #expect(announced)
        let cancelled = try await agentCall(PromptCancelResult.self, agent) { proxy, reply in
            proxy.cancelPrompt(payload: try! WireCoding.encoder.encode(PromptCancelRequest(token: prompt.token)), withReply: reply)
        }
        #expect(cancelled.cancelled == [prompt.token])
        let pending = await h.runtime.policy.pendingCount
        #expect(pending == 0)
        try await h.runtime.stop()
    }

    @Test("the host's tick ends the silent connections of a process that is gone")
    func hostEndsTheSilentConnectionsOfAnEndedProcess() async throws {
        let live = ScriptedLiveness()
        let h = try await host(liveness: live)
        let flow = Flow(
            id: "silent", process: ProcessIdentity(path: "/usr/bin/curl", instanceID: "proc-1"), userID: geteuid(), direction: .outgoing, transport: .tcp,
            remoteAddress: "198.51.100.9", remotePort: 443, timestamp: h.clock.now)
        let decision = ServiceDecision(flowID: "silent", action: .allow, ruleID: nil, reason: "test", hideFromMonitor: false)
        h.runtime.traffic.decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: h.clock.now))
        await h.runtime.settled(on: h.clock)
        #expect(try await h.runtime.traffic.overview(userID: geteuid()).activeConnections == 1)
        live.set("proc-1", alive: false)
        h.clock.advance(ServiceTicker.longestRest * 1.2)
        await h.runtime.settled(on: h.clock)
        #expect(try await h.runtime.traffic.overview(userID: geteuid()).activeConnections == 0)
        try await h.runtime.stop()
    }

    /// `HangWatchTests` has the watch itself. Here: a request of the filter reaches it, and it asks the coordinator. It takes 15 real seconds.
    @Test("a request of the filter with a stuck coordinator ends the host", .timeLimit(.minutes(1)))
    func aStuckCoordinatorIsNoticed() async throws {
        let hangs = LockedBox(0)
        let h = try await host(onHang: { hangs.value += 1 })
        let release = DispatchSemaphore(value: 0)
        let isStuck = LockedBox(false)
        let stuck = Task {
            await h.runtime.policy.answer {
                isStuck.value = true
                release.wait()
            }
        }
        while !isStuck.value { await Task.yield() }
        let listeners = try #require(h.listeners)
        let filter = connection(listeners.provider.endpoint, listeners.providerPin, ProviderRPC.self)
        defer { filter.invalidate() }
        let report = try WireCoding.encoder.encode(FilterAvailabilityReport())
        let proxy = try #require(filter.remoteObjectProxy as? ProviderRPC)
        proxy.filterAvailability(payload: report) { _, _ in }
        let giveUp = Date(timeIntervalSinceNow: 30)
        while hangs.value == 0, Date() < giveUp { try await Task.sleep(for: .milliseconds(100)) }
        release.signal()
        await stuck.value
        #expect(hangs.value == 1, "the watch never saw the stuck coordinator")
        try await h.runtime.stop()
    }
}
