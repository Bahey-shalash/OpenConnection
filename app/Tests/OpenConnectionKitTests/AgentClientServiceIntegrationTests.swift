import Foundation
import PolicyCore
import PolicyService
import PolicyServiceTestSupport
import PolicyWire
import ProcessIdentityBoundary
import CryptoKit
import AgentClient
import Testing
import SharedTestSupport

/// `AgentClient` against the real pinned agent listener. Here, not in the wire package, because only a package that depends on both
/// the client and the service can run them together. Real XPC and the real code identity of the test process: an integration suite.
@Suite(.tags(.integration))
struct AgentClientServiceIntegrationTests {
    private let scratch = ScratchFolder("agent-client")

    func ownPin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let evidence = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try .codeDirectoryHash(#require(evidence.codeDirectoryHash))
    }

    @Test("a client pinned to the real agent fetches prompts, answers one and reads the history")
    func pinnedClientFetchesRespondsAndReadsHistory() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try ownPin()
        let resolved = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: "agent-client-flow", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                assertedHostname: "unverified.example", timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let expectedPrompt) = try await coordinator.evaluate(resolved.flow, principal: resolved.principal) else {
            Issue.record("Expected pending")
            return
        }
        // A reported, allowed flow in the statistics store, which answers the history.
        let directory = scratch.url.appendingPathComponent("history")
        let hub = try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 2, count: 32)), durable: false)
        let historyID = UUID().uuidString
        var allowed = resolved.flow
        allowed.id = historyID
        hub.decisionMade(
            DecisionEvent(
                flow: allowed, decision: ServiceDecision(flowID: historyID, action: .allow, ruleID: nil, reason: "fixture", hideFromMonitor: false),
                source: .policy, at: Date()))
        hub.recordReport(userID: resolved.principal.userID, flowID: historyID, disposition: .allow, sequence: 1, bytesIn: 0, bytesOut: 0, closed: false)
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, traffic: hub, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let prompts = try await client.fetchPrompts()
        #expect(prompts.count == 1)
        #expect(prompts.first?.token == expectedPrompt.token)
        #expect(prompts.first?.flow.verifiedHostnames == nil)
        #expect(prompts.first?.flow.assertedHostname == "unverified.example")
        let decision = try await client.respond(token: expectedPrompt.token, forFlowID: resolved.flow.id, action: .deny)
        #expect(decision.action == .deny)
        let afterResponse = try await client.fetchPrompts()
        #expect(afterResponse.isEmpty)
        let snapshot = try await client.fetchHistory()
        #expect(snapshot.userID == resolved.principal.userID)
        #expect(snapshot.connections.first?.descriptor.historicalVerdict == .allowed)
        try await client.hideHistory(flowID: historyID)
        let hidden = try await client.fetchHistory()
        #expect(hidden.connections.isEmpty)
        #expect(hidden.hiddenConnections == 1)
        await #expect(throws: AgentClientError.invalidAction, "an Ask response is refused") {
            try await client.respond(token: expectedPrompt.token, forFlowID: resolved.flow.id, action: .ask)
        }
    }

    @Test("a client with the wrong server pin is refused by the real transport")
    func wrongServerPinIsRefusedByTheRealTransport() async throws {
        let pin = try ownPin()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: .codeDirectoryHash(Data(repeating: 0, count: 20)), timeoutSeconds: 2)
        defer { client.disconnect() }
        await #expect(throws: (any Error).self, "the wrong server pin is refused") { try await client.fetchPrompts() }
    }
}
