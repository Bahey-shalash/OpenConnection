import XCTest
import Foundation
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import ConnectionHistory
@testable import AgentClient

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    func get() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
private final class HoldingEndpoint: NSObject, AgentRPC, @unchecked Sendable {
    let received: @Sendable () -> Void
    let promptData: Data?
    let responseData: Data?
    private let lock = NSLock()
    private var replies: [@Sendable (Data?, String?) -> Void] = []
    init(promptData: Data? = nil, responseData: Data? = nil, received: @escaping @Sendable () -> Void = {}) {
        self.received = received
        self.promptData = promptData
        self.responseData = responseData
    }
    func prompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        if let promptData {
            reply(promptData, nil)
            received()
            return
        }
        lock.lock()
        replies.append(reply)
        lock.unlock()
        received()
    }
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        if let responseData { reply(responseData, nil) } else { reply(nil, "Unavailable") }
    }
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(nil, "Unavailable") }
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) { reply(false) }
    // Configuration, rule-reply and statistics calls. `configReply` answers all of them with one canned result,
    // or with a stable service error code when `configError` is set. The last payload is kept for assertions.
    var configReply: Data?
    var connection: NSXPCConnection?
    func pushToClient(_ payload: Data) { (connection?.remoteObjectProxy as? AgentChangeReceiver)?.serviceDidChange(payload: payload) }
    func pushDNSToClient(_ payload: Data) { (connection?.remoteObjectProxy as? AgentChangeReceiver)?.dnsDidUpdate?(payload: payload) }
    var configError: String? = "unavailable"
    private let payloadLock = NSLock()
    private var payloads: [String: Data] = [:]
    func lastPayload(_ call: String) -> Data? {
        payloadLock.lock()
        defer { payloadLock.unlock() }
        return payloads[call]
    }
    private func answer(_ call: String, _ payload: Data?, _ reply: @Sendable (Data?, String?) -> Void) {
        payloadLock.lock()
        if let payload { payloads[call] = payload }
        payloadLock.unlock()
        if let configReply { reply(configReply, nil) } else { reply(nil, configError) }
    }
    func respondWithRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("respondWithRule", payload, reply) }
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("configurationRevisions", nil, reply) }
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        answer("configuration", Data([includeBlocklistRules ? 1 : 0]), reply)
    }
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateConfiguration", payload, reply) }
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("settings", nil, reply) }
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateSettings", payload, reply) }
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficTop", payload, reply) }
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficSeries", payload, reply) }
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficConnections", payload, reply) }
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficOverview", nil, reply) }
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("ruleUsage", nil, reply) }
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("hideConnections", payload, reply) }
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("cancelPrompt", payload, reply) }
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("cancelTerminatedPrompts", nil, reply) }
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscriptions", nil, reply) }
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("addSubscription", payload, reply) }
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("removeSubscription", payload, reply) }
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setSubscriptionActive", payload, reply) }
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateSubscription", payload, reply) }
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("activeProfile", nil, reply) }
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setActiveProfile", payload, reply) }
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("networkStatus", nil, reply) }
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("filterVerification", nil, reply) }
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficStatus", nil, reply) }
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscribeToChanges", nil, reply) }
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(configReply != nil) }
    // Identity-change panel, code requirements, re-encryption and log categories.
    func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("dnsMetrics", nil, reply) }
    func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        answer("dnsLog", payload + Data("|\(limit)".utf8), reply)
    }
    func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscribeToDNS", payload, reply) }
    func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(configReply != nil) }
    func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficGeoSummary", payload, reply) }
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("codeRequirements", nil, reply) }
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("resolveIdentityChange", payload, reply) }
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("removeCodeRequirement", payload, reply) }
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("recryptConfiguration", payload, reply) }
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("logCategories", nil, reply) }
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setLogCategory", payload, reply) }
    func sendLateReplies() {
        lock.lock()
        let callbacks = replies
        replies.removeAll()
        lock.unlock()
        for reply in callbacks { reply(Data("[]".utf8), nil) }
    }
}
private final class HoldingListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let listener = NSXPCListener.anonymous()
    let endpoint: HoldingEndpoint
    let pin: PeerCodePin
    init(endpoint: HoldingEndpoint, pin: PeerCodePin) {
        self.endpoint = endpoint
        self.pin = pin
        super.init()
        listener.delegate = self
        listener.resume()
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(pin.requirement)
        connection.exportedInterface = NSXPCInterface(with: AgentRPC.self)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        endpoint.connection = connection
        connection.exportedObject = endpoint
        connection.resume()
        return true
    }
}

final class AgentClientTests: XCTestCase, @unchecked Sendable {
    func ownPin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let evidence = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try .codeDirectoryHash(XCTUnwrap(evidence.codeDirectoryHash))
    }
    func testMandatoryConfigurationValidation() throws {
        let pin = try ownPin()
        XCTAssertThrowsError(try AgentServiceConfiguration(serviceName: "", peerPin: pin))
        XCTAssertThrowsError(try AgentServiceConfiguration(serviceName: "bad service", peerPin: pin))
        XCTAssertThrowsError(try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin, timeoutSeconds: 0))
        XCTAssertThrowsError(try AgentServiceConfiguration(serviceName: "local.service", peerPin: pin, timeoutSeconds: .infinity))
        _ = try AgentServiceConfiguration(serviceName: "local.openconnection.service", peerPin: pin)
    }
    func testGateCancellationBeforeContinuationAndCompletionRaces() async throws {
        let counter = LockedCount()
        let early = ReplyGate { counter.increment() }
        early.finish(.failure(CancellationError()))
        do {
            let _: Data = try await withCheckedThrowingContinuation { continuation in _ = early.install(continuation) }
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        early.finish(.success(Data()))
        XCTAssertEqual(counter.get(), 1)
        let races = LockedCount()
        let gate = ReplyGate { races.increment() }
        let result: Data = try await withCheckedThrowingContinuation { continuation in
            gate.install(continuation)
            DispatchQueue.concurrentPerform(iterations: 100) { _ in gate.finish(.success(Data([7]))) }
        }
        XCTAssertEqual(result, Data([7]))
        XCTAssertEqual(races.get(), 1)
    }
    func testRealPinnedAgentFetchRespondAndHistoricalSnapshot() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try ownPin()
        let resolved = try TrustedFlowResolver.resolve(
            AuditFlowInput(
                id: "agent-client-flow", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                assertedHostname: "unverified.example"))
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        guard case .pending(let expectedPrompt) = try await coordinator.evaluate(resolved.flow, principal: resolved.principal) else {
            return XCTFail("Expected pending")
        }
        let history = try ConnectionHistoryStore()
        let date = Date()
        let historyID = UUID().uuidString
        try await history.open(
            ConnectionDescriptor(
                flowID: historyID, userID: resolved.principal.userID, processInstanceID: resolved.flow.process.instanceID ?? "fixture",
                executablePath: resolved.flow.process.path, remoteAddress: "192.0.2.9", startedAt: date, historicalVerdict: .allowed), now: date)
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator, history: history)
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
        let server = AuthenticatedAgentListener(listener: NSXPCListener.anonymous(), pin: pin, coordinator: coordinator)
        server.activate()
        defer { server.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: .codeDirectoryHash(Data(repeating: 0, count: 20)), timeoutSeconds: 2)
        defer { client.disconnect() }
        do {
            _ = try await client.fetchPrompts()
            XCTFail("Wrong server pin accepted")
        } catch {}
    }
    func testTimeoutAndLateReplyDoNotResumeTwice() async throws {
        let pin = try ownPin()
        let held = expectation(description: "Server received request")
        let endpoint = HoldingEndpoint { held.fulfill() }
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin, timeoutSeconds: 0.5)
        defer { client.disconnect() }
        let result = Task { try await client.fetchPrompts() }
        await fulfillment(of: [held], timeout: 2)
        do {
            _ = try await result.value
            XCTFail("Expected timeout")
        } catch { XCTAssertEqual(error as? AgentClientError, .timedOut) }
        endpoint.sendLateReplies()
    }
    func testCancellationAndDisconnectResolvePendingRequests() async throws {
        let pin = try ownPin()
        let received = expectation(description: "Requests received")
        received.expectedFulfillmentCount = 2
        let endpoint = HoldingEndpoint { received.fulfill() }
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let cancelled = Task { try await client.fetchPrompts() }
        let disconnected = Task { try await client.fetchPrompts() }
        await fulfillment(of: [received], timeout: 2)
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        client.disconnect()
        do {
            _ = try await disconnected.value
            XCTFail("Expected disconnect")
        } catch { XCTAssertEqual(error as? AgentClientError, .disconnected) }
        endpoint.sendLateReplies()
    }
    func testUnownedPromptsMismatchedResponseAndOversizedReplyRejected() async throws {
        let pin = try ownPin()
        var flow = Flow(
            id: "wrong-owner", process: ProcessIdentity(path: "/fixture"), userID: UInt32.max, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1"
        )
        flow.loginSessionID = "unowned-session"
        let rawFlow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(flow))
        let foreignPrompt: [String: Any] = [
            "token": UUID().uuidString, "flow": rawFlow,
            "principal": ["userID": UInt32.max, "sessionID": "unowned-session"], "hideFromMonitor": false
        ]
        let promptData = try JSONSerialization.data(withJSONObject: [foreignPrompt])
        let responseData = Data("{\"flowID\":\"different-flow\",\"action\":\"allow\",\"reason\":\"fixture\",\"hideFromMonitor\":false}".utf8)
        let endpoint = HoldingEndpoint(promptData: promptData, responseData: responseData)
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        do {
            _ = try await client.fetchPrompts()
            XCTFail("Foreign owner/session accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .unauthorizedReply) }
        do {
            _ = try await client.respond(token: UUID(), forFlowID: "expected-flow", action: .allow)
            XCTFail("Unbound response accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .malformedReply) }
        let oversizedEndpoint = HoldingEndpoint(promptData: Data(repeating: 0, count: 8 * 1024 * 1024 + 1))
        let oversizedServer = HoldingListener(endpoint: oversizedEndpoint, pin: pin)
        defer { oversizedServer.listener.invalidate() }
        let bounded = try AgentClient(listenerEndpoint: oversizedServer.listener.endpoint, peerPin: pin)
        defer { bounded.disconnect() }
        do {
            _ = try await bounded.fetchPrompts()
            XCTFail("Oversized reply accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .oversizedReply) }
    }
    // MARK: new calls over the transport, with a held endpoint that returns canned replies

    func testServiceErrorCodesAreMappedAndRevisionConflictCarriesCurrentRevision() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        endpoint.configError = "revision-conflict:7"
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        do {
            _ = try await client.updateConfiguration(ConfigurationChange(expectedRevision: 3, operations: [.deleteRule(id: "x")]))
            XCTFail("expected conflict")
        } catch { XCTAssertEqual(error as? AgentClientError, .service(.revisionConflict(current: 7))) }
        endpoint.configError = "invalid:Missing lifetime token"
        do {
            _ = try await client.configurationRevisions()
            XCTFail("expected invalid")
        } catch { XCTAssertEqual(error as? AgentClientError, .service(.invalid("Missing lifetime token"))) }
        endpoint.configError = "unauthorized"
        do {
            _ = try await client.settings()
            XCTFail("expected unauthorized")
        } catch { XCTAssertEqual(error as? AgentClientError, .service(.unauthorized)) }
    }
    func testRequestsCarryWireEncodedPayloadsAndRepliesDecode() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        endpoint.configReply = Data("{\"revision\":4,\"settingsRevision\":2}".utf8)
        let revs = try await client.configurationRevisions()
        XCTAssertEqual(revs.revision, 4)
        XCTAssertEqual(revs.settingsRevision, 2)
        var rule = Rule(id: "r1", action: .allow, destination: Destination(.domain, "example.com"))
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        endpoint.configReply = Data("{\"revision\":5,\"effectiveMode\":\"interactive\",\"removedRuleIDs\":[]}".utf8)
        let result = try await client.updateConfiguration(ConfigurationChange(expectedRevision: 4, operations: [.upsertRule(rule)]))
        XCTAssertEqual(result.revision, 5)
        let sent = try ConfigurationWire.decoder.decode(ConfigurationChange.self, from: XCTUnwrap(endpoint.lastPayload("updateConfiguration")))
        XCTAssertEqual(sent.expectedRevision, 4)
        XCTAssertEqual(sent.operations.count, 1)
        // Replies that are not valid JSON for the type are rejected, not guessed at.
        endpoint.configReply = Data("not json".utf8)
        do {
            _ = try await client.trafficOverview()
            XCTFail("expected malformed reply")
        } catch { XCTAssertEqual(error as? AgentClientError, .malformedReply) }
        // Oversized change sets never leave the process.
        do {
            _ = try await client.updateConfiguration(ConfigurationChange(expectedRevision: 0, operations: []))
            XCTFail("empty change")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
        do {
            _ = try await client.hideConnections(flowIDs: [])
            XCTFail("no flow ids")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
    }
    func testRespondWithRuleBindsActionAndFlowToTheReply() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let token = UUID()
        func result(flow: String, action: Action) -> Data {
            let decision = "{\"flowID\":\"\(flow)\",\"action\":\"\(action.rawValue)\",\"reason\":\"r\",\"hideFromMonitor\":false}"
            return Data("{\"decision\":\(decision),\"ruleStored\":true,\"ruleID\":\"prompt-1\",\"revision\":9}".utf8)
        }
        endpoint.configReply = result(flow: "f1", action: .allow)
        let ok = try await client.respondWithRule(token: token, forFlowID: "f1", action: .allow, rule: Rule(id: "", action: .allow))
        XCTAssertTrue(ok.ruleStored)
        XCTAssertEqual(ok.ruleID, "prompt-1")
        XCTAssertEqual(ok.revision, 9)
        let sent = try ConfigurationWire.decoder.decode(PromptReply.self, from: XCTUnwrap(endpoint.lastPayload("respondWithRule")))
        XCTAssertEqual(sent.token, token)
        XCTAssertEqual(sent.action, .allow)
        XCTAssertNil(sent.rule?.lifetime?.token)
        endpoint.configReply = result(flow: "other", action: .allow)
        do {
            _ = try await client.respondWithRule(token: token, forFlowID: "f1", action: .allow, rule: nil)
            XCTFail("wrong flow accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .malformedReply) }
        endpoint.configReply = result(flow: "f1", action: .deny)
        do {
            _ = try await client.respondWithRule(token: token, forFlowID: "f1", action: .allow, rule: nil)
            XCTFail("wrong action accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .malformedReply) }
        do {
            _ = try await client.respondWithRule(token: token, forFlowID: "f1", action: .ask, rule: nil)
            XCTFail("ask accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidAction) }
    }
    func testNewCallsEncodePayloadsAndDecodeReplies() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let token = UUID()
        endpoint.configReply = Data("{\"cancelled\":[\"\(token.uuidString)\"]}".utf8)
        let cancelled = try await client.cancelPrompt(token: token, includeOthers: true)
        XCTAssertEqual(cancelled.cancelled, [token])
        let sent = try ConfigurationWire.decoder.decode(PromptCancelRequest.self, from: XCTUnwrap(endpoint.lastPayload("cancelPrompt")))
        XCTAssertEqual(sent.token, token)
        XCTAssertTrue(sent.includeOtherTerminatedOfSameExecutable)
        endpoint.configError = "invalid:process-running"
        endpoint.configReply = nil
        do {
            _ = try await client.cancelTerminatedPrompts()
            XCTFail("expected refusal")
        } catch { XCTAssertEqual(error as? AgentClientError, .service(.invalid("process-running"))) }
        endpoint.configReply = Data("{\"profileID\":\"p1\",\"source\":\"manual\",\"persisted\":true}".utf8)
        let active = try await client.setActiveProfile("p1")
        XCTAssertEqual(active.profileID, "p1")
        XCTAssertEqual(active.source, .manual)
        let change = try ConfigurationWire.decoder.decode(ActiveProfileChange.self, from: XCTUnwrap(endpoint.lastPayload("setActiveProfile")))
        XCTAssertEqual(change.profileID, "p1")
        endpoint.configReply = Data("{\"state\":\"rollback-detected\",\"droppedJobs\":3}".utf8)
        let status = try await client.trafficStatus()
        XCTAssertEqual(status.state, "rollback-detected")
        XCTAssertEqual(status.droppedJobs, 3)
        endpoint.configReply = Data("{\"enabled\":true,\"reportsChecked\":10,\"mismatchCount\":1,\"recent\":[]}".utf8)
        let verification = try await client.filterVerification()
        XCTAssertEqual(verification.mismatchCount, 1)
        endpoint.configReply = Data("{\"id\":\"s1\",\"deleteRules\":false}".utf8)
        do {
            _ = try await client.addSubscription(SubscriptionDescriptor(id: "s1", url: "https://example.com/list.txt", kind: .blocklist, groupID: "g1"))
            XCTFail("reply is not a SubscriptionInfo")
        } catch { XCTAssertEqual(error as? AgentClientError, .malformedReply) }
        let ok = try ConfigurationWire.decoder.decode(SubscriptionDescriptor.self, from: XCTUnwrap(endpoint.lastPayload("addSubscription")))
        XCTAssertEqual(ok.url, "https://example.com/list.txt")
        XCTAssertEqual(ok.kind, .blocklist)
    }
    func testChangeProtectionCallsEncodePayloadsAndDecodeReplies() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let token = UUID()
        endpoint.configReply = Data("{\"action\":\"denyAnyConnection\",\"records\":[],\"removedKeys\":[],\"ruleID\":\"deny-1\"}".utf8)
        let result = try await client.resolveIdentityChange(token: token, action: .denyAnyConnection)
        XCTAssertEqual(result.action, .denyAnyConnection)
        XCTAssertEqual(result.ruleID, "deny-1")
        let sent = try ConfigurationWire.decoder.decode(IdentityChangeReply.self, from: XCTUnwrap(endpoint.lastPayload("resolveIdentityChange")))
        XCTAssertEqual(sent.token, token)
        XCTAssertEqual(sent.action, .denyAnyConnection)
        endpoint.configReply = Data("[]".utf8)
        let left = try await client.removeCodeRequirement(key: "k1")
        XCTAssertTrue(left.isEmpty)
        let removal = try ConfigurationWire.decoder.decode(CodeRequirementRemoval.self, from: XCTUnwrap(endpoint.lastPayload("removeCodeRequirement")))
        XCTAssertEqual(removal.key, "k1")
        do {
            _ = try await client.removeCodeRequirement(key: "")
            XCTFail("empty key accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
        endpoint.configReply = Data(
            "{\"keyIdentifier\":\"new\",\"previousKeyIdentifier\":\"old\",\"revision\":5,\"settingsRevision\":2,\"rewritten\":[\"configuration\"]}".utf8)
        let recrypt = try await client.recryptConfiguration(expectedRevision: 4, newKeyIdentifier: "new")
        XCTAssertEqual(recrypt.revision, 5)
        let request = try ConfigurationWire.decoder.decode(RecryptRequest.self, from: XCTUnwrap(endpoint.lastPayload("recryptConfiguration")))
        XCTAssertEqual(request.expectedRevision, 4)
        XCTAssertEqual(request.newKeyIdentifier, "new")
        do {
            _ = try await client.recryptConfiguration(expectedRevision: 4, newKeyIdentifier: "")
            XCTFail("empty key identifier accepted")
        } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
        endpoint.configReply = Data("[{\"name\":\"policy\",\"level\":\"info\",\"subsystem\":\"org.example\"}]".utf8)
        let levels = try await client.setLogCategory(name: "*", level: .info)
        XCTAssertEqual(levels.first?.level, .info)
        let change = try ConfigurationWire.decoder.decode(LogCategoryChange.self, from: XCTUnwrap(endpoint.lastPayload("setLogCategory")))
        XCTAssertEqual(change.name, "*")
        XCTAssertEqual(change.level, .info)
        endpoint.configError = "forbidden"
        endpoint.configReply = nil
        do {
            _ = try await client.logCategories()
            XCTFail("expected refusal")
        } catch { if case .service = error as? AgentClientError {} else { XCTFail("service error expected, got \(error)") } }
    }
    func testDNSAndGeoCallsEncodePayloadsDecodeRepliesAndReceivePushes() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        endpoint.configReply = Data("{\"stale\":true,\"loggingActive\":false}".utf8)
        let metrics = try await client.dnsMetrics()
        XCTAssertTrue(metrics.stale)
        XCTAssertNil(metrics.report)
        endpoint.configReply = Data("{\"entries\":[],\"lastSequence\":9,\"missed\":2,\"loggingActive\":true,\"capacity\":2000}".utf8)
        var filter = DNSLogFilter()
        filter.afterSequence = 7
        filter.errorsOnly = true
        let log = try await client.dnsLog(filter: filter, limit: 50)
        XCTAssertEqual(log.lastSequence, 9)
        XCTAssertEqual(log.missed, 2)
        let sentLog = try XCTUnwrap(endpoint.lastPayload("dnsLog"))
        let parts = sentLog.split(separator: UInt8(ascii: "|"), maxSplits: 1)
        XCTAssertEqual(String(decoding: parts[1], as: UTF8.self), "50", "the limit travels as its own argument")
        let sentFilter = try ConfigurationWire.decoder.decode(DNSLogFilter.self, from: Data(parts[0]))
        XCTAssertEqual(sentFilter.afterSequence, 7)
        XCTAssertEqual(sentFilter.errorsOnly, true)
        for bad in [0, 1001] {
            do {
                _ = try await client.dnsLog(limit: bad)
                XCTFail("limit \(bad) accepted")
            } catch { XCTAssertEqual(error as? AgentClientError, .invalidConfiguration) }
        }
        endpoint.configReply = Data("{\"metrics\":{\"stale\":false,\"loggingActive\":true},\"lastLogSequence\":4,\"capacity\":2000}".utf8)
        let sub = try await client.subscribeToDNS(DNSSubscription(metrics: true, log: true, includeOtherUsers: true))
        XCTAssertEqual(sub.lastLogSequence, 4)
        let sentSub = try ConfigurationWire.decoder.decode(DNSSubscription.self, from: XCTUnwrap(endpoint.lastPayload("subscribeToDNS")))
        XCTAssertEqual(sentSub.includeOtherUsers, true)
        let pushed = expectation(description: "dns push")
        client.onDNSUpdate = { push in
            XCTAssertEqual(push.lastLogSequence, 6)
            XCTAssertEqual(push.previousLogSequence, 4)
            pushed.fulfill()
        }
        endpoint.pushDNSToClient(Data("{\"sequence\":1,\"entries\":[],\"previousLogSequence\":4,\"lastLogSequence\":6}".utf8))
        endpoint.pushDNSToClient(Data("not json".utf8))  // ignored
        await fulfillment(of: [pushed], timeout: 3)
        endpoint.configReply = Data(
            ("{\"windowSeconds\":3600,\"groupBy\":\"location\",\"groups\":[],\"totalConnections\":0,\"truncated\":false,"
                + "\"databaseAvailable\":true,\"attribution\":\"IP Geolocation by DB-IP\"}")
                .utf8)
        let geo = try await client.trafficGeoSummary(TrafficGeoSummaryQuery(windowSeconds: 600, groupBy: .location, limit: 20))
        XCTAssertEqual(geo.attribution, "IP Geolocation by DB-IP")
        XCTAssertTrue(geo.databaseAvailable)
        let sentGeo = try ConfigurationWire.decoder.decode(TrafficGeoSummaryQuery.self, from: XCTUnwrap(endpoint.lastPayload("trafficGeoSummary")))
        XCTAssertEqual(sentGeo.windowSeconds, 600)
        XCTAssertEqual(sentGeo.limit, 20)
        let unsubscribed = try await client.unsubscribeFromDNS()
        XCTAssertTrue(unsubscribed)
        endpoint.configError = "unavailable"
        endpoint.configReply = nil
        do {
            _ = try await client.dnsMetrics()
            XCTFail("expected a refusal")
        } catch { if case .service = error as? AgentClientError {} else { XCTFail("service error expected, got \(error)") } }
    }
    func testChangeNotificationsArriveOnTheClientsExportedReceiver() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let got = expectation(description: "notification")
        client.onChange = { note in
            XCTAssertEqual(note.kinds, [.configuration, .prompts])
            XCTAssertEqual(note.sequence, 5)
            got.fulfill()
        }
        endpoint.configReply = Data("{\"sequence\":0,\"kinds\":[]}".utf8)
        let first = try await client.subscribeToChanges()
        XCTAssertEqual(first.sequence, 0)
        endpoint.pushToClient(Data("{\"sequence\":5,\"kinds\":[\"configuration\",\"prompts\"]}".utf8))
        await fulfillment(of: [got], timeout: 3)
    }
}
