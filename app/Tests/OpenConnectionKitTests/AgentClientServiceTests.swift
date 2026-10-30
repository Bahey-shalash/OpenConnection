import XCTest
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import CryptoKit
import AgentClient

/// `AgentClient` against the real pinned agent listener. Here, not in the wire package, because only a package that depends on both
/// the client and the service can run them together.
final class AgentClientServiceTests: XCTestCase, @unchecked Sendable {
    func ownPin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let evidence = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try .codeDirectoryHash(XCTUnwrap(evidence.codeDirectoryHash))
    }
    func testRealPinnedAgentFetchRespondAndHistoricalSnapshot() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try ownPin()
        let resolved = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: "agent-client-flow", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                assertedHostname: "unverified.example", timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let expectedPrompt) = try await coordinator.evaluate(resolved.flow, principal: resolved.principal) else {
            return XCTFail("Expected pending")
        }
        // A reported, allowed flow in the statistics store, which answers the history.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oc-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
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
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.token, expectedPrompt.token)
        XCTAssertNil(prompts.first?.flow.verifiedHostnames)
        XCTAssertEqual(prompts.first?.flow.assertedHostname, "unverified.example")
        let decision = try await client.respond(token: expectedPrompt.token, forFlowID: resolved.flow.id, action: .deny)
        XCTAssertEqual(decision.action, .deny)
        let afterResponse = try await client.fetchPrompts()
        XCTAssertTrue(afterResponse.isEmpty)
        let snapshot = try await client.fetchHistory()
        XCTAssertEqual(snapshot.userID, resolved.principal.userID)
        XCTAssertEqual(snapshot.connections.first?.descriptor.historicalVerdict, .allowed)
        try await client.hideHistory(flowID: historyID)
        let hidden = try await client.fetchHistory()
        XCTAssertTrue(hidden.connections.isEmpty)
        XCTAssertEqual(hidden.hiddenConnections, 1)
        do {
            _ = try await client.respond(token: expectedPrompt.token, forFlowID: resolved.flow.id, action: .ask)
            XCTFail("Ask response accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidAction) }
    }
    func testWrongServerPinRejectsActualTransport() async throws {
        let pin = try ownPin()
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: .codeDirectoryHash(Data(repeating: 0, count: 20)), timeoutSeconds: 2)
        defer { client.disconnect() }
        do {
            _ = try await client.fetchPrompts()
            XCTFail("Wrong server pin accepted")
        } catch {}
    }
}
