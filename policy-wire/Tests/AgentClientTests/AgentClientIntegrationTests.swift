import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import AgentClient

/// The client against a real anonymous XPC listener that checks the client's code signature, so the suite needs Security and XPC.
@Suite(.tags(.integration))
struct AgentClientIntegrationTests {
    func ownPin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let evidence = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try .codeDirectoryHash(#require(evidence.codeDirectoryHash))
    }

    @Test("timeout and late reply do not resume twice")
    func timeoutAndLateReplyDoNotResumeTwice() async throws {
        let pin = try ownPin()
        let held = Occurrence()
        let endpoint = HoldingEndpoint { held.fulfill() }
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin, timeoutSeconds: 0.5)
        defer { client.disconnect() }
        let result = Task { try await client.fetchPrompts() }
        await held.wait(timeout: .seconds(2))
        await #expect(throws: AgentClientError.timedOut, "Expected timeout") { try await result.value }
        endpoint.sendLateReplies()
    }

    @Test("cancellation and disconnect resolve pending requests")
    func cancellationAndDisconnectResolvePendingRequests() async throws {
        let pin = try ownPin()
        let received = Occurrence(times: 2)
        let endpoint = HoldingEndpoint { received.fulfill() }
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let cancelled = Task { try await client.fetchPrompts() }
        let disconnected = Task { try await client.fetchPrompts() }
        await received.wait(timeout: .seconds(2))
        cancelled.cancel()
        await #expect(throws: CancellationError.self, "Expected cancellation") { try await cancelled.value }
        client.disconnect()
        await #expect(throws: AgentClientError.disconnected, "Expected disconnect") { try await disconnected.value }
        endpoint.sendLateReplies()
    }

    @Test("a connection that ends says so once, with nobody asking")
    func aConnectionThatEndsSaysSoOnce() async throws {
        let pin = try ownPin()
        let received = Occurrence()
        let server = HoldingListener(endpoint: HoldingEndpoint { received.fulfill() }, pin: pin)
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        let lost = LockedBox(0)
        let told = Occurrence()
        client.onLost = {
            lost.value += 1
            told.fulfill()
        }
        let request = Task { try await client.fetchPrompts() }
        await received.wait(timeout: .seconds(2))
        #expect(lost.value == 0)
        client.disconnect()
        await told.wait(timeout: .seconds(2))
        client.disconnect()
        #expect(lost.value == 1)
        _ = try? await request.value
        server.listener.invalidate()
    }

    @Test("unowned prompts, a response for another flow and an oversized reply are rejected")
    func unownedPromptsMismatchedResponseAndOversizedReplyRejected() async throws {
        let pin = try ownPin()
        var flow = Flow(
            id: "wrong-owner", process: ProcessIdentity(path: "/fixture"), userID: UInt32.max, direction: .outgoing, transport: .tcp,
            remoteAddress: "192.0.2.1", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "unowned-session"
        let rawFlow = try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(flow))
        let foreignPrompt: [String: Any] = [
            "token": UUID().uuidString, "flow": rawFlow,
            "principal": ["userID": UInt32.max, "sessionID": "unowned-session"], "hideFromMonitor": false
        ]
        let promptData = try JSONSerialization.data(withJSONObject: [foreignPrompt])
        let responseData = Data("{\"flowID\":\"a-flow\",\"action\":\"deny\",\"reason\":\"fixture\",\"hideFromMonitor\":false}".utf8)
        let endpoint = HoldingEndpoint(promptData: promptData, responseData: responseData)
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        await #expect(throws: AgentClientError.unauthorizedReply, "Foreign owner/session accepted") { try await client.fetchPrompts() }
        await #expect(throws: AgentClientError.malformedReply, "A reply with another action accepted") {
            try await client.respond(token: UUID(), action: .allow)
        }
        let oversizedEndpoint = HoldingEndpoint(promptData: Data(repeating: 0, count: 8 * 1024 * 1024 + 1))
        let oversizedServer = HoldingListener(endpoint: oversizedEndpoint, pin: pin)
        defer { oversizedServer.listener.invalidate() }
        let bounded = try AgentClient(listenerEndpoint: oversizedServer.listener.endpoint, peerPin: pin)
        defer { bounded.disconnect() }
        await #expect(throws: AgentClientError.oversizedReply, "Oversized reply accepted") { try await bounded.fetchPrompts() }
    }

    @Test("the question of a system program is accepted, with the principal of its own connection")
    func theQuestionOfASystemProgramIsAccepted() async throws {
        let pin = try ownPin()
        var flow = Flow(
            id: "daemon", process: ProcessIdentity(path: "/fixture"), userID: 0, direction: .incoming, transport: .tcp, remoteAddress: "192.0.2.1",
            timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        flow.loginSessionID = "audit-session:100000"
        func fetch(_ principal: AgentPrincipal) async throws -> [Prompt] {
            let prompt = Prompt(token: UUID(), flow: flow, principal: principal, ruleID: nil, hideFromMonitor: false)
            let server = HoldingListener(endpoint: HoldingEndpoint(promptData: try WireCoding.encoder.encode([prompt])), pin: pin)
            defer { server.listener.invalidate() }
            let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
            defer { client.disconnect() }
            return try await client.fetchPrompts()
        }
        #expect(try await fetch(AgentPrincipal(userID: 0, sessionID: "audit-session:100000")).map(\.flow.id) == ["daemon"])
        await #expect(throws: AgentClientError.unauthorizedReply) { _ = try await fetch(AgentPrincipal(userID: 0, sessionID: "audit-session:1")) }
    }

    @Test("a history may hold connections of system accounts, but none of another person")
    func aHistoryMayHoldConnectionsOfSystemAccounts() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        func answer(_ owners: [UInt32], for viewer: UInt32? = nil) throws {
            let records = owners.map { owner in
                ConnectionRecord(
                    descriptor: ConnectionDescriptor(
                        flowID: UUID().uuidString, userID: owner, processInstanceID: "p", executablePath: "/tool", remoteAddress: "192.0.2.1",
                        startedAt: Date(timeIntervalSince1970: 1_800_000_000), historicalVerdict: .allowed), latest: nil, timeline: [])
            }
            endpoint.historyData = try WireCoding.encoder.encode(
                UserHistorySnapshot(
                    userID: viewer ?? client.principal.userID, totalTraffic: TrafficCounter(), hiddenTraffic: TrafficCounter(), connectionsOpened: 0,
                    hiddenConnections: 0, connections: records, timeline: [], hiddenTimeline: []))
        }
        let me = client.principal.userID
        try answer([me, 0, 65])
        #expect(try await client.fetchHistory().connections.map(\.descriptor.userID) == [me, 0, 65])
        try answer([me, me &+ 1])
        await #expect(throws: AgentClientError.unauthorizedReply) { try await client.fetchHistory() }
        try answer([me], for: 0)
        await #expect(throws: AgentClientError.unauthorizedReply, "the reply itself is the caller's") { try await client.fetchHistory() }
    }

    // MARK: new calls over the transport, with a held endpoint that returns canned replies

    @Test("service error codes are mapped and revision conflict carries current revision")
    func serviceErrorCodesAreMappedAndRevisionConflictCarriesCurrentRevision() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        endpoint.configError = "revision-conflict:7"
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        await #expect(throws: AgentClientError.service(.revisionConflict(current: 7)), "expected conflict") {
            try await client.updateConfiguration(ConfigurationChange(expectedRevision: 3, operations: [.deleteRule(id: "x")]))
        }
        endpoint.configError = "invalid:Missing lifetime token"
        await #expect(throws: AgentClientError.service(.invalid("Missing lifetime token")), "expected invalid") { try await client.configurationRevisions() }
        endpoint.configError = "unauthorized"
        await #expect(throws: AgentClientError.service(.unauthorized), "expected unauthorized") { try await client.settings() }
    }

    @Test("requests carry wire encoded payloads and replies decode")
    func requestsCarryWireEncodedPayloadsAndRepliesDecode() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        endpoint.configReply = Data("{\"revision\":4,\"settingsRevision\":2}".utf8)
        let revs = try await client.configurationRevisions()
        #expect(revs.revision == 4)
        #expect(revs.settingsRevision == 2)
        var rule = Rule(id: "r1", action: .allow, destination: Destination(.domain, "example.com"))
        rule.lifetime = Lifetime(.untilDate, deadline: Date(timeIntervalSince1970: 1_900_000_000))
        endpoint.configReply = Data("{\"revision\":5,\"effectiveMode\":\"interactive\",\"removedRuleIDs\":[]}".utf8)
        let result = try await client.updateConfiguration(ConfigurationChange(expectedRevision: 4, operations: [.upsertRule(rule)]))
        #expect(result.revision == 5)
        let sent = try WireCoding.decoder.decode(ConfigurationChange.self, from: #require(endpoint.lastPayload("updateConfiguration")))
        #expect(sent.expectedRevision == 4)
        #expect(sent.operations.count == 1)
        // Replies that are not valid JSON for the type are rejected, not guessed at.
        endpoint.configReply = Data("not json".utf8)
        await #expect(throws: AgentClientError.malformedReply, "expected malformed reply") { try await client.trafficOverview() }
        // Oversized change sets never leave the process.
        await #expect(throws: AgentClientError.invalidConfiguration, "empty change") {
            try await client.updateConfiguration(ConfigurationChange(expectedRevision: 0, operations: []))
        }
        await #expect(throws: AgentClientError.invalidConfiguration, "no flow ids") { try await client.hideConnections(flowIDs: []) }
    }

    @Test("respond with rule binds action and flow to the reply")
    func respondWithRuleBindsActionAndFlowToTheReply() async throws {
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
        let ok = try await client.respondWithRule(token: token, action: .allow, rule: Rule(id: "", action: .allow))
        #expect(ok.ruleStored)
        #expect(ok.ruleID == "prompt-1")
        #expect(ok.revision == 9)
        let sent = try WireCoding.decoder.decode(PromptReply.self, from: #require(endpoint.lastPayload("respondWithRule")))
        #expect(sent.token == token)
        #expect(sent.action == .allow)
        #expect(sent.rule?.lifetime?.token == nil)
        endpoint.configReply = result(flow: "other", action: .allow)
        let equal = try await client.respondWithRule(token: token, action: .allow, rule: nil)
        #expect(equal.decision.flowID == "other", "the connection shown closed, and an equal one got the answer")
        endpoint.configReply = result(flow: "f1", action: .deny)
        await #expect(throws: AgentClientError.malformedReply, "wrong action accepted") {
            try await client.respondWithRule(token: token, action: .allow, rule: nil)
        }
        await #expect(throws: AgentClientError.invalidAction, "ask accepted") {
            try await client.respondWithRule(token: token, action: .ask, rule: nil)
        }
    }

    @Test("the cancel, profile, status, verification and subscription calls encode payloads and decode replies")
    func newCallsEncodePayloadsAndDecodeReplies() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let token = UUID()
        endpoint.configReply = Data("{\"cancelled\":[\"\(token.uuidString)\"]}".utf8)
        let cancelled = try await client.cancelPrompt(token: token, includeOthers: true)
        #expect(cancelled.cancelled == [token])
        let sent = try WireCoding.decoder.decode(PromptCancelRequest.self, from: #require(endpoint.lastPayload("cancelPrompt")))
        #expect(sent.token == token)
        #expect(sent.includeOtherTerminatedOfSameExecutable)
        endpoint.configError = "invalid:process-running"
        endpoint.configReply = nil
        await #expect(throws: AgentClientError.service(.invalid("process-running")), "expected refusal") { try await client.cancelTerminatedPrompts() }
        endpoint.configReply = Data("{\"profileID\":\"p1\",\"source\":\"manual\",\"persisted\":true}".utf8)
        let active = try await client.setActiveProfile("p1")
        #expect(active.profileID == "p1")
        #expect(active.source == .manual)
        let change = try WireCoding.decoder.decode(ActiveProfileChange.self, from: #require(endpoint.lastPayload("setActiveProfile")))
        #expect(change.profileID == "p1")
        endpoint.configReply = Data("{\"state\":\"rollback-detected\",\"droppedJobs\":3}".utf8)
        let status = try await client.trafficStatus()
        #expect(status.state == .rollbackDetected)
        #expect(status.droppedJobs == 3)
        endpoint.configReply = Data("{\"enabled\":true,\"reportsChecked\":10,\"mismatchCount\":1,\"recent\":[]}".utf8)
        let verification = try await client.filterVerification()
        #expect(verification.mismatchCount == 1)
        endpoint.configReply = Data("{\"id\":\"s1\",\"deleteRules\":false}".utf8)
        await #expect(throws: AgentClientError.malformedReply, "reply is not a SubscriptionInfo") {
            try await client.addSubscription(SubscriptionDescriptor(id: "s1", url: "https://example.com/list.txt", kind: .blocklist, groupID: "g1"))
        }
        let ok = try WireCoding.decoder.decode(SubscriptionDescriptor.self, from: #require(endpoint.lastPayload("addSubscription")))
        #expect(ok.url == "https://example.com/list.txt")
        #expect(ok.kind == .blocklist)
    }

    @Test("change protection calls encode payloads and decode replies")
    func changeProtectionCallsEncodePayloadsAndDecodeReplies() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let token = UUID()
        endpoint.configReply = Data("{\"action\":\"denyAnyConnection\",\"records\":[],\"removedKeys\":[],\"ruleID\":\"deny-1\"}".utf8)
        let result = try await client.resolveIdentityChange(token: token, action: .denyAnyConnection)
        #expect(result.action == .denyAnyConnection)
        #expect(result.ruleID == "deny-1")
        let sent = try WireCoding.decoder.decode(IdentityChangeReply.self, from: #require(endpoint.lastPayload("resolveIdentityChange")))
        #expect(sent.token == token)
        #expect(sent.action == .denyAnyConnection)
        endpoint.configReply = Data("[]".utf8)
        let left = try await client.removeCodeRequirement(key: "k1")
        #expect(left.isEmpty)
        let removal = try WireCoding.decoder.decode(CodeRequirementRemoval.self, from: #require(endpoint.lastPayload("removeCodeRequirement")))
        #expect(removal.key == "k1")
        await #expect(throws: AgentClientError.invalidConfiguration, "empty key accepted") { try await client.removeCodeRequirement(key: "") }
        endpoint.configReply = Data(
            "{\"keyIdentifier\":\"new\",\"previousKeyIdentifier\":\"old\",\"revision\":5,\"settingsRevision\":2,\"rewritten\":[\"configuration\"]}".utf8)
        let recrypt = try await client.recryptConfiguration(expectedRevision: 4, newKeyIdentifier: "new")
        #expect(recrypt.revision == 5)
        let request = try WireCoding.decoder.decode(RecryptRequest.self, from: #require(endpoint.lastPayload("recryptConfiguration")))
        #expect(request.expectedRevision == 4)
        #expect(request.newKeyIdentifier == "new")
        await #expect(throws: AgentClientError.invalidConfiguration, "empty key identifier accepted") {
            try await client.recryptConfiguration(expectedRevision: 4, newKeyIdentifier: "")
        }
        endpoint.configReply = Data("[{\"name\":\"policy\",\"level\":\"info\",\"subsystem\":\"org.example\"}]".utf8)
        let levels = try await client.setLogCategory(name: "*", level: .info)
        #expect(levels.first?.level == .info)
        let change = try WireCoding.decoder.decode(LogCategoryChange.self, from: #require(endpoint.lastPayload("setLogCategory")))
        #expect(change.name == "*")
        #expect(change.level == .info)
        endpoint.configError = "forbidden"
        endpoint.configReply = nil
        await expectServiceRefusal("expected refusal") { _ = try await client.logCategories() }
    }

    @Test("DNS and geo calls encode payloads decode replies and receive pushes")
    func dnsAndGeoCallsEncodePayloadsDecodeRepliesAndReceivePushes() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        endpoint.configReply = Data("{\"stale\":true,\"loggingActive\":false}".utf8)
        let metrics = try await client.dnsMetrics()
        #expect(metrics.stale)
        #expect(metrics.report == nil)
        endpoint.configReply = Data("{\"entries\":[],\"lastSequence\":9,\"missed\":2,\"loggingActive\":true,\"capacity\":2000}".utf8)
        var filter = DNSLogFilter()
        filter.afterSequence = 7
        filter.errorsOnly = true
        let log = try await client.dnsLog(filter: filter, limit: 50)
        #expect(log.lastSequence == 9)
        #expect(log.missed == 2)
        let sentLog = try #require(endpoint.lastPayload("dnsLog"))
        let parts = sentLog.split(separator: UInt8(ascii: "|"), maxSplits: 1)
        #expect(String(decoding: parts[1], as: UTF8.self) == "50", "the limit travels as its own argument")
        let sentFilter = try WireCoding.decoder.decode(DNSLogFilter.self, from: Data(parts[0]))
        #expect(sentFilter.afterSequence == 7)
        #expect(sentFilter.errorsOnly == true)
        for bad in [0, 1001] {
            await #expect(throws: AgentClientError.invalidConfiguration, "limit \(bad) accepted") { try await client.dnsLog(limit: bad) }
        }
        endpoint.configReply = Data("{\"metrics\":{\"stale\":false,\"loggingActive\":true},\"lastLogSequence\":4,\"capacity\":2000}".utf8)
        let sub = try await client.subscribeToDNS(DNSSubscription(metrics: true, log: true, includeOtherUsers: true))
        #expect(sub.lastLogSequence == 4)
        let sentSub = try WireCoding.decoder.decode(DNSSubscription.self, from: #require(endpoint.lastPayload("subscribeToDNS")))
        #expect(sentSub.includeOtherUsers == true)
        let pushed = Occurrence()
        let pushes = LockedBox<DNSPush?>(nil)
        client.onDNSUpdate = { push in
            pushes.value = push
            pushed.fulfill()
        }
        endpoint.pushDNSToClient(Data("{\"sequence\":1,\"entries\":[],\"previousLogSequence\":4,\"lastLogSequence\":6}".utf8))
        endpoint.pushDNSToClient(Data("not json".utf8))  // ignored
        await pushed.wait(timeout: .seconds(3))
        #expect(pushes.value?.lastLogSequence == 6)
        #expect(pushes.value?.previousLogSequence == 4)
        endpoint.configReply = Data(
            ("{\"windowSeconds\":3600,\"groupBy\":\"location\",\"groups\":[],\"totalConnections\":0,\"truncated\":false,"
                + "\"databaseAvailable\":true,\"attribution\":\"IP Geolocation by DB-IP\"}")
                .utf8)
        let geo = try await client.trafficGeoSummary(TrafficGeoSummaryQuery(windowSeconds: 600, groupBy: .location, limit: 20))
        #expect(geo.attribution == "IP Geolocation by DB-IP")
        #expect(geo.databaseAvailable)
        let sentGeo = try WireCoding.decoder.decode(TrafficGeoSummaryQuery.self, from: #require(endpoint.lastPayload("trafficGeoSummary")))
        #expect(sentGeo.windowSeconds == 600)
        #expect(sentGeo.limit == 20)
        let unsubscribed = try await client.unsubscribeFromDNS()
        #expect(unsubscribed)
        endpoint.configError = "unavailable"
        endpoint.configReply = nil
        await expectServiceRefusal("expected a refusal") { _ = try await client.dnsMetrics() }
    }

    @Test("the destination list and the history erase reach the service with their requests")
    func theDestinationListAndTheHistoryEraseReachTheServiceWithTheirRequests() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        endpoint.configReply = Data(
            ("[{\"process\":\"/usr/bin/curl\",\"host\":\"example.com\",\"firstSeen\":1,\"lastSeen\":2,\"connections\":3,\"allowed\":2,\"denied\":1,"
                + "\"bytesIn\":4,\"bytesOut\":5,\"userID\":501}]").utf8)
        var query = TrafficDestinationsQuery(sort: .totalBytesDescending, limit: 7, offset: 1)
        query.windowSeconds = 86_400 * 365
        query.process = "/usr/bin/curl"
        let rows = try await client.trafficDestinations(query)
        #expect(rows.map(\.host) == ["example.com"])
        #expect(rows.first?.connections == 3)
        let sent = try WireCoding.decoder.decode(TrafficDestinationsQuery.self, from: #require(endpoint.lastPayload("trafficDestinations")))
        #expect(sent.windowSeconds == Int64(86_400 * 365))
        #expect(sent.sort == .totalBytesDescending)
        #expect(sent.limit == 7)
        #expect(sent.process == "/usr/bin/curl")
        endpoint.configReply = Data(#"{"connections":9,"destinations":4,"ruleUsage":0,"generation":12}"#.utf8)
        let kept = try await client.eraseHistory()
        #expect(kept == EraseHistoryResult(connections: 9, destinations: 4, ruleUsage: 0, generation: 12))
        let plain = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: #require(endpoint.lastPayload("eraseHistory")))
        #expect(plain.includeRuleUsage == nil, "rule usage stays by default")
        _ = try await client.eraseHistory(includeRuleUsage: true)
        let everything = try WireCoding.decoder.decode(EraseHistoryRequest.self, from: #require(endpoint.lastPayload("eraseHistory")))
        #expect(everything.includeRuleUsage == true)
        endpoint.configError = "unauthorized"
        endpoint.configReply = nil
        await expectServiceRefusal("expected a refusal") { _ = try await client.eraseHistory() }
    }

    @Test("change notifications arrive on the client's exported receiver")
    func changeNotificationsArriveOnTheClientsExportedReceiver() async throws {
        let pin = try ownPin()
        let endpoint = HoldingEndpoint()
        let server = HoldingListener(endpoint: endpoint, pin: pin)
        defer { server.listener.invalidate() }
        let client = try AgentClient(listenerEndpoint: server.listener.endpoint, peerPin: pin)
        defer { client.disconnect() }
        let got = Occurrence()
        let notes = LockedBox<ChangeNotification?>(nil)
        client.onChange = { note in
            notes.value = note
            got.fulfill()
        }
        endpoint.configReply = Data("{\"sequence\":0,\"kinds\":[]}".utf8)
        let first = try await client.subscribeToChanges()
        #expect(first.sequence == 0)
        endpoint.pushToClient(Data("{\"sequence\":5,\"kinds\":[\"configuration\",\"prompts\"]}".utf8))
        await got.wait(timeout: .seconds(3))
        #expect(notes.value?.kinds == [.configuration, .prompts])
        #expect(notes.value?.sequence == 5)
    }
}
