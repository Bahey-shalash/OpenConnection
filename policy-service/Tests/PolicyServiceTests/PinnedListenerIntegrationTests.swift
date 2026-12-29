import Foundation
import PolicyCore
import PolicyWire
import PolicyWireTestSupport
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// Every role's listener over real anonymous XPC: a peer of the pinned code is served, any other peer is refused.
@Suite(.tags(.integration))
struct PinnedListenerIntegrationTests {
    /// Whether one call's reply block ran (true) or the connection failed first (false).
    func ready(_ endpoint: NSXPCListenerEndpoint, _ proto: Protocol, _ send: (AnyObject, @escaping @Sendable () -> Void) -> Void) async -> Bool {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: proto)
        connection.resume()
        defer { connection.invalidate() }
        return await replyDelivered(connection, send)
    }

    /// DIP-SVC-04: the provider and lifecycle listeners refuse a peer that fails their pin, as the agent listener does
    /// (`wrongCodePinRejectsRealMessage` below), and deliver their own calls to a peer that passes it.
    @Test("each role refuses a peer that fails its pin")
    func eachRoleRefusesAPeerThatFailsItsPin() async throws {
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0, count: 20))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let right = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        for (pin, expected) in [(wrong, false), (right, true)] {
            let provider = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])))
            let lifecycle = AuthenticatedLifecycleListener(listener: .anonymous(), pin: pin, tracker: ProcessLifecycleTracker())
            provider.activate()
            lifecycle.activate()
            let providerReady = await ready(provider.listener.endpoint, ProviderRPC.self) { proxy, done in (proxy as? ProviderRPC)?.ready { _ in done() } }
            let lifecycleReady = await ready(lifecycle.listener.endpoint, LifecycleRPC.self) { proxy, done in (proxy as? LifecycleRPC)?.ready { _ in done() } }
            #expect(providerReady == expected, "provider, right pin \(expected)")
            #expect(lifecycleReady == expected, "lifecycle, right pin \(expected)")
            await provider.stop()
            lifecycle.invalidate()
        }
    }

    @Test("a peer of the pinned code is served and answers its own prompt")
    func anonymousXPCPinnedToActualCodeResolvesOwnedPrompt() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let resolved = try TrustedFlowResolver.ownProcess.resolve(
            AuditFlowInput(
                id: "ipc-flow", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let hash = try #require(resolved.primaryEvidence.codeDirectoryHash)
        let pin = try PeerCodePin.codeDirectoryHash(hash)
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let prompt) = try await service.evaluate(resolved.flow, principal: resolved.principal) else {
            Issue.record("Expected prompt")
            return
        }
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: service, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let fetched = try #require(await agentReply(connection) { $0.prompts(withReply: $1) }, "the prompt list was answered")
        #expect(fetched.error == nil)
        let prompts = try WireCoding.decoder.decode([Prompt].self, from: #require(fetched.data))
        #expect(prompts.count == 1)
        #expect(prompts.first?.token == prompt.token)
        let responded = try #require(
            await agentReply(connection) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }, "the user response was answered")
        #expect(responded.error == nil)
        let decoded = try WireCoding.decoder.decode(ServiceDecision.self, from: #require(responded.data))
        #expect(decoded.action == .allow)
        let decision = await service.decision(for: resolved.flow.id)
        #expect(decision?.action == .allow)
    }

    @Test("a peer that fails the code pin never reaches the exported object")
    func wrongCodePinRejectsRealMessage() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: try .codeDirectoryHash(Data(repeating: 0, count: 20)), coordinator: service, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let reached = await replyDelivered(connection) { proxy, done in (proxy as? AgentRPC)?.prompts { _, _ in done() } }
        #expect(!reached, "Wrong-code peer reached exported object")
    }

    /// Pins invariants.md X02 and X25: a connection taken for the app's by its process number still has to send as the app, so a number that
    /// passed from one process to another gives nothing.
    @Test("a connection taken for the app's is pinned to the app")
    func aConnectionTakenForTheAppsIsPinnedToTheApp() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let role = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let app = try PeerCodePin.codeDirectoryHash(Data(repeating: 0, count: 20))
        for (origin, expected) in [(ClientOrigin.direct, false), (.terminal, true)] {
            let server = AuthenticatedAgentListener(
                listener: .anonymous(), pin: role, coordinator: try PolicyCoordinator(policy: Policy(rules: [])), writers: .listed([]),
                originClassifier: FixedClientOrigin(origin, directPin: app))
            server.activate()
            let reached = await ready(server.listener.endpoint, AgentRPC.self) { proxy, done in (proxy as? AgentRPC)?.prompts { _, _ in done() } }
            #expect(reached == expected, "\(origin)")
            await server.stop()
        }
        #expect(SignedAppOriginClassifier(app: app).directPin?.requirement == app.requirement)
    }
}
