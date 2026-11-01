import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import DaemonHost

/// Ended processes through the running host.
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
}
