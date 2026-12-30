import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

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

/// The provider role over real code-pinned anonymous XPC: identity, flow ownership, the active profile and the fail mode the filter reads.
@Suite(.tags(.integration))
struct ProviderEndpointIntegrationTests {
    let scratch = ScratchFolder("service")
    func provider(_ connection: NSXPCConnection, _ send: (any ProviderRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ReplyOnce(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? ProviderRPC else {
                gate.finish(.failure(WireFailure.malformed))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }

    func agent(_ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ReplyOnce(continuation)
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ gate.finish(.failure($0)) }) as? AgentRPC else {
                gate.finish(.failure(WireFailure.malformed))
                return
            }
            send(proxy) { gate.reply($0, $1) }
        }
    }

    @Test("the real provider identity, the agent response and the connection ownership work end to end")
    func realProviderIdentityAgentResponseAndConnectionOwnership() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hub = try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 4, count: 32)), durable: false)
        let policy = try PolicyCoordinator(policy: Policy(rules: []), observer: hub)
        let requests = LockedBox(0)
        let providerServer = AuthenticatedProviderListener(
            listener: NSXPCListener.anonymous(), pin: pin, coordinator: policy, flowResolver: .ownProcess, traffic: hub,
            onRequest: { requests.value += 1 })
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
        #expect(try WireCoding.decoder.decode(ProviderEvaluation.self, from: firstData).state == .pending)
        await #expect(throws: (any Error).self, "Other connection stole flow lease") {
            _ = try await provider(second) { $0.evaluate(payload: payload, withReply: $1) }
        }
        await #expect(throws: (any Error).self, "Other connection read flow") {
            _ = try await provider(second) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
        }
        #expect(requests.value == 2, "each flow asked about is heard by the one who watches for a hang, a poll is not")
        let promptData = try await agent(user) { $0.prompts(withReply: $1) }
        let prompts = try WireCoding.decoder.decode([Prompt].self, from: promptData)
        #expect(prompts.count == 1)
        let prompt = try #require(prompts.first)
        #expect(prompt.flow.verifiedHostnames == nil)
        #expect(prompt.flow.assertedHostname == "not-verified.example")
        _ = try await agent(user) { $0.respond(token: prompt.token.uuidString, action: "allow", withReply: $1) }
        let verdictData = try await provider(first) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
        let verdict = try WireCoding.decoder.decode(ProviderEvaluation.self, from: verdictData)
        #expect(verdict.state == .decided)
        #expect(verdict.decision?.action == .allow)
        let report = ProviderReport(
            flowID: envelope.id, disposition: .allow,
            observation: TrafficObservation(sequence: 1, observedAt: Date(), sent: 100, received: 200))
        let reportData = try WireCoding.encoder.encode(report)
        let recorded = try await provider(first) { proxy, reply in proxy.report(payload: reportData) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(recorded == Data([1]))
        let snapshotData = try await agent(user) { $0.history(withReply: $1) }
        let snapshot = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: snapshotData)
        #expect(snapshot.connections.count == 1)
        #expect(snapshot.connections.first?.descriptor.historicalVerdict == .allowed)
        #expect(snapshot.totalTraffic == TrafficCounter(sent: 100, received: 200))
        #expect(snapshot.connections.first?.descriptor.verifiedHostnames == [])
        let hidden = try await agent(user) { proxy, reply in proxy.hide(flowID: envelope.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(hidden == Data([1]))
        let nextReport = try WireCoding.encoder.encode(
            ProviderReport(
                flowID: envelope.id, disposition: .allow,
                observation: TrafficObservation(sequence: 2, observedAt: Date(), sent: 150, received: 250)))
        let nextRecorded = try await provider(first) { proxy, reply in proxy.report(payload: nextReport) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(nextRecorded == Data([1]))
        let hiddenData = try await agent(user) { $0.history(withReply: $1) }
        let hiddenSnapshot = try WireCoding.decoder.decode(UserHistorySnapshot.self, from: hiddenData)
        #expect(hiddenSnapshot.connections.isEmpty)
        #expect(hiddenSnapshot.hiddenTraffic == TrafficCounter(sent: 150, received: 250))
        #expect(!(String(decoding: hiddenData, as: UTF8.self).contains(envelope.id.uuidString)))
        let changedDisposition = try WireCoding.encoder.encode(
            ProviderReport(
                flowID: envelope.id, disposition: .deny,
                observation: TrafficObservation(sequence: 3, observedAt: Date(), sent: 150, received: 250)))
        let changedAccepted = try await provider(first) { proxy, reply in proxy.report(payload: changedDisposition) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(changedAccepted == Data([0]))
        let retired = try await provider(first) { proxy, reply in proxy.retire(flowID: envelope.id.uuidString) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(retired == Data([1]))
        await #expect(throws: (any Error).self, "Retired flow still exposed") {
            _ = try await provider(first) { $0.poll(flowID: envelope.id.uuidString, withReply: $1) }
        }
        let huge = Data(repeating: 0, count: 65_537)
        await #expect(throws: (any Error).self, "Oversize payload accepted") {
            _ = try await provider(first) { $0.evaluate(payload: huge, withReply: $1) }
        }
    }

    let work = Profile(id: "work", name: "Work", mode: .silentDeny)

    @Test("provider role learns the active profile and nothing else")
    func providerRoleLearnsTheActiveProfileAndNothingElse() async throws {
        let h = try await ServiceHarness.make(profiles: [work, Profile(id: "home", name: "Home")])
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        func fetch() async throws -> ActiveDNSProfileReply {
            try WireCoding.decoder.decode(ActiveDNSProfileReply.self, from: try await h.providerCall(provider) { $0.activeDNSProfile(withReply: $1) })
        }
        let first = try await fetch()
        #expect(first.profileID == nil)
        let change = try WireCoding.encoder.encode(ActiveProfileChange(profileID: "work"))
        _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: change, withReply: $1) }
        let second = try await fetch()
        #expect(second.profileID == "work")
        #expect(second.changedAt != nil)
        let clear = try WireCoding.encoder.encode(ActiveProfileChange(profileID: nil))
        _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: clear, withReply: $1) }
        let third = try await fetch()
        #expect(third.profileID == nil, "clearing is reported as nil, distinct from an error")
        #expect(third.settingsRevision == first.settingsRevision, "a profile switch changes no settings")
        let settings = SettingsChange(expectedRevision: try #require(first.settingsRevision), data: Data(#"{"schema":1,"settings":{}}"#.utf8))
        _ = try await h.configuration.updateSettings(settings)
        #expect(try await fetch().settingsRevision != first.settingsRevision, "the proxy learns that its settings may have changed")
        // The reply carries only the id and time: no mode, no rules.
        let raw = String(decoding: try await h.providerCall(provider) { $0.activeDNSProfile(withReply: $1) }, as: UTF8.self)
        #expect(!(raw.contains("silentDeny") || raw.contains("rules")))
    }

    /// The app wrote the profile of that moment into the proxy's settings. A proxy that starts later would start with an old one.
    @Test("the proxy's settings name the profile that is active now, not the one of when they were stored")
    func theProxysSettingsNameTheProfileActiveNow() async throws {
        let h = try await ServiceHarness.make(profiles: [work, Profile(id: "home", name: "Home")])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let stored = #"{"activeProfile":"home","schema":1,"source":"system"}"#
        let data = try JSONSerialization.data(withJSONObject: ["schema": 1, "settings": ["dnsProxy": stored]] as [String: Any])
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: await h.configuration.settings().revision, data: data))
        func proxySettings(with profile: String?) async throws -> String? {
            let change = try WireCoding.encoder.encode(ActiveProfileChange(profileID: profile))
            _ = try await h.agentCall(agent) { $0.setActiveProfile(payload: change, withReply: $1) }
            return await h.configuration.dnsProxySettings().map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(try await proxySettings(with: "work") == stored.replacingOccurrences(of: "home", with: "work"))
        #expect(try await proxySettings(with: "home") == stored)
        #expect(try await proxySettings(with: nil) == #"{"schema":1,"source":"system"}"#)
    }

    @Test("provider call fails instead of answering nil when the service cannot answer")
    func providerCallFailsInsteadOfAnsweringNilWhenTheServiceCannotAnswer() async throws {
        // A coordinator without a configuration service has no profile source: the provider must see an error, not "no profile".
        let coordinator = try PolicyCoordinator(policy: Policy(rules: []))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        let pin = try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
        let listener = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: coordinator, flowResolver: .ownProcess)
        listener.activate()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let answer: (Data?, String?) = await withCheckedContinuation { continuation in
            (connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: (nil, "transport")) } as! ProviderRPC).activeDNSProfile {
                continuation.resume(returning: ($0, $1))
            }
        }
        #expect(answer.0 == nil)
        #expect(answer.1 == ServiceReplyError.unavailable.wire)
    }

    func failModeSettings(_ mode: String) throws -> Data {
        let json = #"{"schema":1,"settings":{"general":{"filterFailMode":"\#(mode)"}}}"#
        return try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(json.utf8)))
    }

    func availability(_ h: ServiceHarness, _ provider: NSXPCConnection, _ report: FilterAvailabilityReport) async throws -> FilterAvailabilityReply {
        let payload = try WireCoding.encoder.encode(report)
        let data = try await h.providerCall(provider) { $0.filterAvailability(payload: payload, withReply: $1) }
        return try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: data)
    }

    @Test("the mode a writer saves reaches the filter and its counts reach the status")
    func theModeAWriterSavesReachesTheFilterAndItsCountsReachTheStatus() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let before = try await availability(h, provider, FilterAvailabilityReport())
        #expect(before.failMode == .allow, "no stored setting is allow")
        let change = try failModeSettings("denyAll")
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: change, withReply: $1) }
        let after = try await availability(h, provider, FilterAvailabilityReport(withoutDecision: 3, overloaded: 2, denied: 1))
        #expect(after.failMode == .denyAll)
        _ = try await availability(h, provider, FilterAvailabilityReport(withoutDecision: 4, overloaded: 1, denied: 4))
        let status = try await h.agentDecode(FilterVerificationStatus.self, agent) { $0.filterVerification(withReply: $1) }
        let totals = try #require(status.availability)
        #expect(totals.failMode == .denyAll)
        #expect([totals.withoutDecision, totals.overloaded, totals.denied] == [7, 3, 5], "reports add up, overload counted on its own")
        #expect(totals.lastReportAt != nil)
        #expect(!status.enabled, "the counts are kept with checking off")
    }

    /// The app says "Protected" on this alone, so it has to follow the connections and nothing else.
    @Test("the status says which provider is connected, and that it is gone once its connection ended")
    func theStatusSaysWhichProviderIsConnected() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        func connected() async throws -> [Bool?] {
            let status = try await h.agentDecode(FilterVerificationStatus.self, agent) { $0.filterVerification(withReply: $1) }
            return [status.filterConnected, status.dnsProxyConnected]
        }
        #expect(try await connected() == [false, false])
        let filter = h.connectProvider()
        _ = try await availability(h, filter, FilterAvailabilityReport())
        #expect(try await connected() == [true, false])
        let proxy = h.connectProvider()
        _ = try await h.providerCall(proxy) { $0.activeDNSProfile(withReply: $1) }
        #expect(try await connected() == [true, true])
        await h.changes.flush()
        _ = try await h.agentCall(agent) { $0.configurationRevisions(withReply: $1) }
        recorder.clear()
        filter.invalidate()
        #expect(await recorder.waitFor { $0.contains(.filterVerification) }, "the app is told without asking")
        #expect(try await connected() == [false, true])
    }

    /// The app shows encryption as on because of this alone. That settings were stored proves nothing about the proxy.
    @Test("the status names the settings the DNS proxy says it runs with, and a change is told")
    func theStatusNamesTheSettingsTheProxyRuns() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        let proxy = h.connectProvider()
        func report(_ fingerprint: String?) async throws -> String? {
            let metrics = DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: Date()), settingsFingerprint: fingerprint)
            let payload = try WireCoding.encoder.encode(metrics)
            _ = try? await h.providerCall(proxy) { $0.sendDNSMetrics(payload: payload, withReply: $1) }
            let status = try await h.agentDecode(FilterVerificationStatus.self, agent) { $0.filterVerification(withReply: $1) }
            return status.dnsProxySettingsFingerprint
        }
        #expect(try await report(nil) == nil, "an older proxy does not say")
        #expect(try await report("a") == "a")
        await h.changes.flush()
        _ = try await h.agentCall(agent) { $0.configurationRevisions(withReply: $1) }
        recorder.clear()
        #expect(try await report("b") == "b")
        #expect(await recorder.waitFor { $0.contains(.filterVerification) }, "the app is told without asking")
    }

    /// Changing the mode is `AgentOperation.updateSettings`, a writer's call; the provider role can only read it.
    @Test("only a writer changes the mode")
    func onlyAWriterChangesTheMode() async throws {
        #expect(AgentOperation.updateSettings.authority == OperationAuthority(.writer, origin: .access(.changeSettings)))
        #expect(ProviderOperation.filterAvailability.authority == OperationAuthority(.boundConnection))
        let h = try await ServiceHarness.make(writers: [geteuid() &+ 1])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let change = try failModeSettings("denyAll")
        await #expect(throws: ServiceReplyError.unauthorized, "a user who is not a writer changed the fail mode") {
            _ = try await h.agentCall(agent) { $0.updateSettings(payload: change, withReply: $1) }
        }
        let reply = try await availability(h, provider, FilterAvailabilityReport())
        #expect(reply.failMode == .allow)
    }

    @Test("a malformed report is refused")
    func aMalformedReportIsRefused() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        await #expect(throws: (any Error).self, "a malformed report was accepted") {
            _ = try await h.providerCall(provider) { $0.filterAvailability(payload: Data("nonsense".utf8), withReply: $1) }
        }
        let status = h.configuration.filterVerifier.status()
        #expect(status.availability == nil, "nothing was recorded")
    }
}
