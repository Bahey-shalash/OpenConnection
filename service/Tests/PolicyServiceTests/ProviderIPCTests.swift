import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import CryptoKit
import TrafficStats
@testable import PolicyService
import PolicyWire

private enum WireFailure: Error { case malformed, remote(String) }
private final class ReplyOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, any Error>?
    init(_ continuation: CheckedContinuation<Data, any Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, any Error>) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(with: result)
    }
    func reply(_ data: Data?, _ error: String?) {
        if let error {
            finish(.failure(WireFailure.remote(error)))
        } else if let data {
            finish(.success(data))
        } else {
            finish(.failure(WireFailure.malformed))
        }
    }
}
final class ProviderIPCTests: XCTestCase, @unchecked Sendable {
    private func provider(_ connection: NSXPCConnection, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ReplyOnce(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? ProviderRPC else {
                gate.finish(.failure(WireFailure.malformed))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }
    private func agent(_ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ReplyOnce(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? AgentRPC else {
                gate.finish(.failure(WireFailure.malformed))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }
    func testRealProviderIdentityAgentResponseAndConnectionOwnership() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
        let directory = try makeTestDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false)
        let policy = try PolicyCoordinator(policy: Policy(rules: []), observer: hub)
        let providerServer = AuthenticatedProviderListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: policy, flowResolver: .ownProcess, traffic: hub)
        let agentServer = AuthenticatedAgentListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: policy, traffic: hub, writers: .listed([]))
        providerServer.activate()
        agentServer.activate()
        defer {
            providerServer.invalidate()
            agentServer.invalidate()
        }
        func connect(_ endpoint: NSXPCListenerEndpoint, _ type: Protocol) -> NSXPCConnection {
            let result = NSXPCConnection(listenerEndpoint: endpoint)
            result.setCodeSigningRequirement(pin.requirement)
            result.remoteObjectInterface = NSXPCInterface(with: type)
            result.resume()
            return result
        }
        let first = connect(providerServer.listener.endpoint, ProviderRPC.self)
        let second = connect(providerServer.listener.endpoint, ProviderRPC.self)
        let user = connect(agentServer.listener.endpoint, AgentRPC.self)
        defer {
            first.invalidate()
            second.invalidate()
            user.invalidate()
        }
        let envelope = ProviderFlowEnvelope(
            id: UUID(), sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.7", remotePort: 443,
            assertedHostname: "not-verified.example", observedAt: Date())
        let payload = try WireCoding.encoder.encode(envelope)
        let firstData = try await provider(first) { $0.evaluate(payload: payload, withReply: $1) }
        XCTAssertEqual(try WireCoding.decoder.decode(ProviderEvaluation.self, from: firstData).state, .pending)
        do {
            _ = try await provider(second) { $0.evaluate(payload: payload, withReply: $1) }
            XCTFail("Other connection stole flow lease")
        } catch {}
        do {
            _ = try await provider(second) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
            XCTFail("Other connection read flow")
        } catch {}
        let promptData = try await agent(user) { $0.prompts(withReply: $1) }
        let prompts = try WireCoding.decoder.decode([Prompt].self, from: promptData)
        XCTAssertEqual(prompts.count, 1)
        let prompt = try XCTUnwrap(prompts.first)
        XCTAssertNil(prompt.flow.verifiedHostnames)
        XCTAssertEqual(prompt.flow.assertedHostname, "not-verified.example")
        _ = try await agent(user) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        let verdictData = try await provider(first) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
        let verdict = try WireCoding.decoder.decode(ProviderEvaluation.self, from: verdictData)
        XCTAssertEqual(verdict.state, .decided)
        XCTAssertEqual(verdict.decision?.action, .allow)
        let report = ProviderReport(
            flowID: envelope.id, disposition: .allow,
            observation: TrafficObservation(sequence: 1, observedAt: Date(), sent: 100, received: 200))
        let reportData = try WireCoding.encoder.encode(report)
        let recorded = try await provider(first) { proxy, reply in proxy.report(payload: reportData) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(recorded, Data([1]))
        let snapshotData = try await agent(user) { $0.history(withReply: $1) }
        let snapshot = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: snapshotData)
        XCTAssertEqual(snapshot.connections.count, 1)
        XCTAssertEqual(snapshot.connections.first?.descriptor.historicalVerdict, .allowed)
        XCTAssertEqual(snapshot.totalTraffic, TrafficCounter(sent: 100, received: 200))
        XCTAssertEqual(snapshot.connections.first?.descriptor.verifiedHostnames, [])
        let hidden = try await agent(user) { proxy, reply in proxy.hide(flowID: envelope.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(hidden, Data([1]))
        let nextReport = try WireCoding.encoder.encode(
            ProviderReport(
                flowID: envelope.id, disposition: .allow,
                observation: TrafficObservation(sequence: 2, observedAt: Date(), sent: 150, received: 250)))
        let nextRecorded = try await provider(first) { proxy, reply in proxy.report(payload: nextReport) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(nextRecorded, Data([1]))
        let hiddenData = try await agent(user) { $0.history(withReply: $1) }
        let hiddenSnapshot = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: hiddenData)
        XCTAssertTrue(hiddenSnapshot.connections.isEmpty)
        XCTAssertEqual(hiddenSnapshot.hiddenTraffic, TrafficCounter(sent: 150, received: 250))
        XCTAssertFalse(String(decoding: hiddenData, as: UTF8.self).contains(envelope.id.uuidString))
        let changedDisposition = try WireCoding.encoder.encode(
            ProviderReport(
                flowID: envelope.id, disposition: .deny,
                observation: TrafficObservation(sequence: 3, observedAt: Date(), sent: 150, received: 250)))
        let changedAccepted = try await provider(first) { proxy, reply in proxy.report(payload: changedDisposition) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(changedAccepted, Data([0]))
        let retired = try await provider(first) { proxy, reply in proxy.retire(flowID: envelope.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(retired, Data([1]))
        do {
            _ = try await provider(first) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
            XCTFail("Retired flow still exposed")
        } catch {}
        let huge = Data(repeating: 0, count: 65_537)
        do {
            _ = try await provider(first) { $0.evaluate(payload: huge, withReply: $1) }
            XCTFail("Oversize payload accepted")
        } catch {}
    }
}
