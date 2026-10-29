import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

private final class ReplyCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    func set(_ data: Data?) {
        lock.lock()
        defer { lock.unlock() }
        value = data
    }
    func get() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class AgentIPCTests: XCTestCase, @unchecked Sendable {
    func testPeerPinRejectsInvalidInputs() throws {
        XCTAssertThrowsError(try PeerCodePin.developer(team: "bad\"or true", bundleIdentifier: "local.app"))
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.app\" or true"))
        XCTAssertThrowsError(try PeerCodePin.codeDirectoryHash(Data([0])))
        _ = try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.openconnection.agent")
    }
    func testDNSProxySettingsTravelAsOpaqueJSONTextInTheAppSettings() throws {
        let text = #"{"schema":1,"source":"system"}"#
        let envelope = try JSONSerialization.data(withJSONObject: ["schema": 1, "settings": ["dnsProxy": text, "security": [:] as [String: Any]]])
        XCTAssertEqual(ServiceSettings(json: envelope).dnsProxy, Data(text.utf8))
        XCTAssertNil(ServiceSettings(json: try JSONSerialization.data(withJSONObject: ["settings": ["dnsProxy": ""]])).dnsProxy)
        XCTAssertNil(
            ServiceSettings(json: try JSONSerialization.data(withJSONObject: ["settings": ["dnsProxy": ["schema": 1]]])).dnsProxy, "only JSON text is carried")
    }
    func testPinForTheAppAndItsCommandLineToolMatchesExactlyThoseIdentifiers() throws {
        XCTAssertEqual(
            try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.openconnection.app").requirement,
            "anchor apple generic and certificate leaf[subject.OU] = \"ABCDEFGHIJ\" and identifier \"local.openconnection.app\"")
        XCTAssertEqual(
            try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", "local.openconnection.cli"]).requirement,
            "anchor apple generic and certificate leaf[subject.OU] = \"ABCDEFGHIJ\" and "
                + "(identifier \"local.openconnection.app\" or identifier \"local.openconnection.cli\")"
        )
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: []))
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", ""]))
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", "x\" or true"]))
    }
    func testAnonymousXPCPinnedToActualCodeResolvesOwnedPrompt() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let resolved = try TrustedFlowResolver.ownProcess.resolve(
            AuditFlowInput(
                id: "ipc-flow", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
                timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
        let hash = try XCTUnwrap(resolved.primaryEvidence.codeDirectoryHash)
        let pin = try PeerCodePin.codeDirectoryHash(hash)
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let prompt) = try await service.evaluate(resolved.flow, principal: resolved.principal) else { return XCTFail("Expected prompt") }
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: service, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let fetched = expectation(description: "Authenticated prompt list")
        fetched.assertForOverFulfill = false
        let captured = ReplyCapture()
        let proxy = try XCTUnwrap(
            connection.remoteObjectProxyWithErrorHandler { error in
                XCTFail("XPC: \(error)")
                fetched.fulfill()
            } as? AgentRPC)
        proxy.prompts { data, error in
            captured.set(data)
            XCTAssertNil(error)
            do {
                let prompts = try WireCoding.decoder.decode([Prompt].self, from: XCTUnwrap(data))
                XCTAssertEqual(prompts.count, 1)
                XCTAssertEqual(prompts.first?.token, prompt.token)
            } catch { XCTFail("Decode: \(error)") }
            fetched.fulfill()
        }
        await fulfillment(of: [fetched], timeout: 5)
        guard captured.get() != nil else { return }
        let responded = expectation(description: "Authenticated user response")
        responded.assertForOverFulfill = false
        proxy.respond(token: prompt.token.uuidString, action: "allow") { data, error in
            XCTAssertNil(error)
            do {
                let decoded = try WireCoding.decoder.decode(ServiceDecision.self, from: XCTUnwrap(data))
                XCTAssertEqual(decoded.action, .allow)
            } catch { XCTFail("Decode: \(error)") }
            responded.fulfill()
        }
        await fulfillment(of: [responded], timeout: 5)
        let decision = await service.decision(for: resolved.flow.id)
        XCTAssertEqual(decision?.action, .allow)
    }
    func testWrongCodePinRejectsRealMessage() async throws {
        let service = try PolicyCoordinator(policy: Policy(rules: []))
        let server = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: try .codeDirectoryHash(Data(repeating: 0, count: 20)), coordinator: service, writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let rejected = expectation(description: "Peer requirement rejects mismatch")
        rejected.assertForOverFulfill = false
        let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in rejected.fulfill() } as? AgentRPC)
        proxy.prompts { _, _ in
            XCTFail("Wrong-code peer reached exported object")
            rejected.fulfill()
        }
        await fulfillment(of: [rejected], timeout: 5)
    }
}
