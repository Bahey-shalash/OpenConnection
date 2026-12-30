import Clocks
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The agent role over real code-pinned anonymous XPC: what is delivered where, what a pinned user who is not a writer may read,
/// the optional calls, canonical identifiers, the origin gate on the RPC wiring, and change subscriptions.
@Suite(.tags(.integration))
struct AgentEndpointIntegrationTests {
    let scratch = ScratchFolder("service")
    var me: UInt32 { geteuid() }

    /// Pins invariants.md X01: a call of one role is not delivered on another role's listener.
    @Test("calls of one role are not delivered on another")
    func callsOfOneRoleAreNotDeliveredOnAnother() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let providerAsAgent = h.connect(h.providerServer.listener.endpoint, AgentRPC.self)
        let legacy = await replyDelivered(providerAsAgent) { proxy, done in (proxy as? AgentRPC)?.prompts { _, _ in done() } }
        #expect(!legacy, "an agent call on the provider listener")
        let agentAsProvider = h.connect(h.agentServer.listener.endpoint, ProviderRPC.self)
        let flowCall = await replyDelivered(agentAsProvider) { proxy, done in (proxy as? ProviderRPC)?.evaluate(payload: Data("{}".utf8)) { _, _ in done() } }
        #expect(!flowCall, "a provider call on the agent listener")
        let lifecycle = AuthenticatedLifecycleListener(listener: .anonymous(), pin: h.pin, tracker: ProcessLifecycleTracker())
        lifecycle.activate()
        defer { lifecycle.invalidate() }
        let lifecycleAsProvider = h.connect(lifecycle.listener.endpoint, ProviderRPC.self)
        let providerOnLifecycle = await replyDelivered(lifecycleAsProvider) { proxy, done in
            (proxy as? ProviderRPC)?.evaluate(payload: Data("{}".utf8)) { _, _ in done() }
        }
        #expect(!providerOnLifecycle, "a provider call on the lifecycle listener")
        let lifecycleAsAgent = h.connect(lifecycle.listener.endpoint, AgentRPC.self)
        let agentOnLifecycle = await replyDelivered(lifecycleAsAgent) { proxy, done in (proxy as? AgentRPC)?.configurationRevisions { _, _ in done() } }
        #expect(!agentOnLifecycle, "an agent call on the lifecycle listener")
        // The lifecycle role's own call is delivered on its listener.
        let own = h.connect(lifecycle.listener.endpoint, LifecycleRPC.self)
        let ready = await replyDelivered(own) { proxy, done in (proxy as? LifecycleRPC)?.ready { _ in done() } }
        #expect(ready)
        await h.shutdown()
    }

    /// Pins invariants.md X14: every optional call, and every call that needs a subsystem, answers `unavailable` without it.
    @Test("optional and subsystem calls answer unavailable")
    func optionalAndSubsystemCallsAnswerUnavailable() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let server = AuthenticatedAgentListener(
            listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])), writers: .listed([]))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let empty = Data("{}".utf8)
        let geoQuery = try WireCoding.encoder.encode(TrafficGeoSummaryQuery())
        let schedule = try WireCoding.encoder.encode(SubscriptionScheduleChange(id: "x", updateIntervalSeconds: 3600))
        let calls: [(String, (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)] = [
            ("dnsMetrics", { $0.dnsMetrics?(withReply: $1) }), ("dnsLog", { $0.dnsLog?(payload: empty, limit: 10, withReply: $1) }),
            ("subscribeToDNS", { $0.subscribeToDNS?(payload: Data(#"{"metrics":true,"log":true}"#.utf8), withReply: $1) }),
            ("trafficGeoSummary", { $0.trafficGeoSummary?(payload: geoQuery, withReply: $1) }),
            ("setSubscriptionSchedule", { $0.setSubscriptionSchedule?(payload: schedule, withReply: $1) }),
            ("subscriptions", { $0.subscriptions(withReply: $1) }), ("subscribeToChanges", { $0.subscribeToChanges(withReply: $1) }),
            ("configurationRevisions", { $0.configurationRevisions(withReply: $1) }), ("trafficOverview", { $0.trafficOverview(withReply: $1) }),
            ("codeRequirements", { $0.codeRequirements(withReply: $1) })
        ]
        for (name, send) in calls {
            let reply = await agentReply(connection, send)
            #expect(reply?.data == nil, "\(name)")
            #expect(reply?.error == "unavailable", "\(name)")
        }
    }

    /// Pins invariants.md X22: a pinned user who is not a writer may make every read.
    @Test("every read works for a pinned user who is not a writer")
    func everyReadWorksForAPinnedUserWhoIsNotAWriter() async throws {
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: SecurityCodeSigning.shared, clock: SystemClock())
        let h = try await ServiceHarness.make(
            writers: [me &+ 1], subscriptions: FakeSubscriptions(), identityGuard: guardian, dns: DNSTelemetryHub())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent(receiver: ChangeRecorder())
        let top = try WireCoding.encoder.encode(TrafficTopQuery(dimension: .process))
        let series = try WireCoding.encoder.encode(TrafficSeriesQuery(from: 1_800_000_000, to: 1_800_000_600, step: 60))
        let connections = try WireCoding.encoder.encode(TrafficConnectionsQuery())
        let geo = try WireCoding.encoder.encode(TrafficGeoSummaryQuery())
        let filter = try WireCoding.encoder.encode(DNSLogFilter())
        let entries = try WireCoding.encoder.encode(BlocklistEntriesRequest(groupID: "none", revision: 1, start: 0))
        let reads: [(String, (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)] = [
            ("configurationRevisions", { $0.configurationRevisions(withReply: $1) }),
            ("configuration", { $0.configuration(includeBlocklistRules: false, withReply: $1) }), ("settings", { $0.settings(withReply: $1) }),
            ("trafficTop", { $0.trafficTop(payload: top, withReply: $1) }), ("trafficSeries", { $0.trafficSeries(payload: series, withReply: $1) }),
            ("trafficConnections", { $0.trafficConnections(payload: connections, withReply: $1) }), ("trafficOverview", { $0.trafficOverview(withReply: $1) }),
            ("ruleUsage", { $0.ruleUsage(withReply: $1) }), ("trafficStatus", { $0.trafficStatus(withReply: $1) }),
            ("trafficGeoSummary", { $0.trafficGeoSummary?(payload: geo, withReply: $1) }), ("history", { $0.history(withReply: $1) }),
            ("prompts", { $0.prompts(withReply: $1) }), ("subscriptions", { $0.subscriptions(withReply: $1) }),
            ("activeProfile", { $0.activeProfile(withReply: $1) }), ("networkStatus", { $0.networkStatus(withReply: $1) }),
            ("filterVerification", { $0.filterVerification(withReply: $1) }), ("codeRequirements", { $0.codeRequirements(withReply: $1) }),
            ("dnsMetrics", { $0.dnsMetrics?(withReply: $1) }), ("dnsLog", { $0.dnsLog?(payload: filter, limit: 10, withReply: $1) }),
            ("subscribeToChanges", { $0.subscribeToChanges(withReply: $1) }), ("blocklistEntries", { $0.blocklistEntries?(payload: entries, withReply: $1) })
        ]
        for (name, send) in reads {
            do { _ = try await h.agentCall(agent, send) } catch { Issue.record("\(name): \(error)") }
        }
        // A write from the same connection is refused, so the reads above did not pass by accident.
        let write = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        await #expect(throws: ServiceReplyError.unauthorized, "a non-writer changed the mode") {
            _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: write, withReply: $1) }
        }
        await h.shutdown()
    }

    /// Pins invariants.md X24 (owner decision 2): without a writer list the writers are the members of the `admin` group. A member
    /// may make a writer-only change and change the settings; a pinned user outside the group is refused both, yet still reads and
    /// answers their own prompt.
    @Test("without a writer list the admin group members are the writers", arguments: [true, false])
    func withoutAWriterListTheAdminGroupMembersAreTheWriters(admin: Bool) async throws {
        let h = try await ServiceHarness.make(writers: nil, admins: admin ? [me] : [me &+ 1])
        let provider = h.connectProvider()
        let agent = h.connectAgent()
        let change = try WireCoding.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        let settings = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        let read = try await h.agentDecode(SettingsSnapshot.self, agent) { $0.settings(withReply: $1) }
        #expect(read.callerIsWriter == admin, "the settings read reports the caller's standing")
        if admin {
            let result = try await h.agentDecode(ConfigurationChangeResult.self, agent) { $0.updateConfiguration(payload: change, withReply: $1) }
            #expect(result.effectiveMode == .silentDeny, "a writer-only operation")
            _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) }
        } else {
            for (name, write) in [("mode", change), ("settings", settings)] {
                await #expect(throws: ServiceReplyError.unauthorized, "a user outside admin changed the \(name)") {
                    _ = try await h.agentCall(agent) {
                        name == "mode" ? $0.updateConfiguration(payload: write, withReply: $1) : $0.updateSettings(payload: write, withReply: $1)
                    }
                }
            }
            _ = try await h.agentCall(agent) { $0.configuration(includeBlocklistRules: true, withReply: $1) }
            _ = try await h.admit(provider, address: "192.0.2.60")
            let prompts = try await h.prompts(agent)
            let prompt = try #require(prompts.first)
            let bare = try WireCoding.encoder.encode(PromptReply(token: prompt.token, action: .deny))
            let answered = try await h.agentDecode(PromptReplyResult.self, agent) { $0.respondWithRule(payload: bare, withReply: $1) }
            #expect(answered.decision.action == .deny)
        }
        await h.shutdown()
    }

    /// Pins invariants.md X16: lower-case flow IDs are refused on every flow call.
    @Test("identifiers must be canonical")
    func identifiersMustBeCanonical() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow", action: .allow)])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let admitted = try await h.admit(provider, address: "192.0.2.10")
        let upper = admitted.id.uuidString
        let lower = upper.lowercased()
        #expect(upper != lower)
        let pollLower = await pollAnswer(h, provider, lower)
        #expect(pollLower == "Invalid flow identifier")
        let pollUpper = await pollAnswer(h, provider, upper)
        #expect(pollUpper == nil)
        let retireLower = try await h.providerCall(provider) { proxy, reply in proxy.retire(flowID: lower) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(retireLower == Data([0]))
        let hideLower = try await h.agentCall(agent) { proxy, reply in proxy.hide(flowID: lower) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(hideLower == Data([0]))
        let request = try WireCoding.encoder.encode(HideRequest(flowIDs: [lower]))
        await #expect(throws: ServiceReplyError.invalid("Flow IDs must be canonical UUIDs"), "a lower-case flow ID was accepted") {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: request, withReply: $1) }
        }
        let tooMany = try WireCoding.encoder.encode(HideRequest(flowIDs: Array(repeating: upper, count: 10_001)))
        await #expect(throws: ServiceReplyError.invalid("Flow IDs must be canonical UUIDs"), "more than 10,000 IDs were accepted") {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: tooMany, withReply: $1) }
        }
        let respond = try await respondAnswer(h, agent, token: "not-a-uuid")
        #expect(respond == "Invalid response")
        let retireUpper = try await h.providerCall(provider) { proxy, reply in proxy.retire(flowID: upper) { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(retireUpper == Data([1]))
        await h.shutdown()
    }

    /// Pins invariants.md X26: log-level and subscription writes from a terminal need "Allow access via Terminal", administrators included.
    @Test("log level and subscription writes from a terminal need their permission")
    func logLevelAndSubscriptionWritesFromATerminalNeedTheSetting() async throws {
        let h = try await ServiceHarness.make(writers: nil, origin: .terminal, subscriptions: FakeSubscriptions())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let level = try WireCoding.encoder.encode(LogCategoryChange(name: "policy", level: .info))
        let add = try WireCoding.encoder.encode(SubscriptionDescriptor(id: "l", url: "https://lists.example/l.txt", kind: .blocklist, groupID: "l"))
        for (name, send) in [
            (
                "setLogCategory",
                { (proxy: any AgentRPC, reply: @escaping @Sendable (Data?, String?) -> Void) in proxy.setLogCategory(payload: level, withReply: reply) }
            ),
            ("logCategories", { $0.logCategories(withReply: $1) }), ("addSubscription", { $0.addSubscription(payload: add, withReply: $1) })
        ] as [(String, (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)] {
            await #expect(throws: ServiceReplyError.unauthorized, "\(name) from a terminal") {
                _ = try await h.agentCall(agent, send)
            }
        }
        let current = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(
                expectedRevision: current,
                data: Data(
                    #"{"settings":{"security":{"allowTerminalAccess":true,"programAccess":["changeRules","changeSettings"],"programAccessUntil":4000000000}}}"#
                        .utf8)))
        _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) }
        _ = try await h.agentCall(agent) { $0.logCategories(withReply: $1) }
        await h.shutdown()
    }

    /// Pins invariants.md X27 (SRP-SVC-06): `ruleUsage` follows the rule of every other per-user read. A writer sees every user's counts
    /// only while "Hide my connections from other users" is off (it is on by default); a user who is not a writer sees their own.
    @Test(
        "rule usage merges other users only for a writer while the hide setting is off",
        arguments: [(true, true, UInt64(1)), (true, false, 2), (false, false, 1)])
    func ruleUsageMergesOtherUsersOnlyForAWriterWhileTheHideSettingIsOff(writer: Bool, hide: Bool, expected: UInt64) async throws {
        let h = try await ServiceHarness.make(admins: writer ? [me] : [])
        if !hide {
            let current = await h.configuration.settings().revision
            _ = try await h.configuration.updateSettings(
                SettingsChange(expectedRevision: current, data: Data(#"{"settings":{"security":{"hideConnectionsFromOtherUsers":false}}}"#.utf8)))
        }
        h.hub.recordRuleMatch(ruleID: "r1", userID: me)
        h.hub.recordRuleMatch(ruleID: "r1", userID: me &+ 1)
        await h.hub.drain()
        let usage = try await h.agentDecode([RuleUsageEntry].self, h.connectAgent()) { $0.ruleUsage(withReply: $1) }
        #expect(usage.first { $0.ruleID == "r1" }?.matchCount == expected, "writer \(writer), hide \(hide)")
        await h.shutdown()
    }

    /// Pins invariants.md X28 and X31 (BUG-SVC-09): a connection holds at most one change subscription.
    @Test("a connection holds one change subscription")
    func aConnectionHoldsOneChangeSubscription() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let first = try await h.agentDecode(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        #expect(first.sequence == 0)
        #expect(first.kinds == [])
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        #expect(h.changes.subscriberCount == 1, "subscribing again replaces the earlier subscription")
        // Many subscribes without waiting for the replies. Each one replaces the earlier subscription under one lock, so the count is
        // one whatever order they run in (BUG-SVC-09).
        let replies = Occurrence(times: 40)
        let proxy = try #require(agent.remoteObjectProxyWithErrorHandler { _ in } as? AgentRPC)
        for _ in 0..<40 { proxy.subscribeToChanges { _, _ in replies.fulfill() } }
        await replies.wait(timeout: .seconds(10), "every subscribe answered")
        #expect(h.changes.subscriberCount == 1, "concurrent subscribes leave exactly one subscription")
        let unsubscribed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromChanges { reply(Data([$0 ? 1 : 0]), nil) } }
        #expect(unsubscribed == Data([1]))
        #expect(h.changes.subscriberCount == 0, "no subscription outlives the unsubscribe")
        await h.shutdown()
    }

    /// Pins invariants.md X31 (BUG-SVC-09) for the DNS subscription: concurrent subscribes leave one, and an unsubscribe removes it.
    @Test("a connection holds one DNS subscription")
    func aConnectionHoldsOneDNSSubscription() async throws {
        let dns = DNSTelemetryHub()
        let h = try await ServiceHarness.make(dns: dns)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent(receiver: ChangeRecorder())
        let payload = try WireCoding.encoder.encode(DNSSubscription())
        let replies = Occurrence(times: 40)
        let proxy = try #require(agent.remoteObjectProxyWithErrorHandler { _ in } as? AgentRPC)
        for _ in 0..<40 { proxy.subscribeToDNS?(payload: payload) { _, _ in replies.fulfill() } }
        await replies.wait(timeout: .seconds(10), "every subscribe answered")
        #expect(dns.subscriberCount == 1, "concurrent subscribes leave exactly one subscription")
        let unsubscribed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromDNS?(withReply: { reply(Data([$0 ? 1 : 0]), nil) }) }
        #expect(unsubscribed == Data([1]))
        #expect(dns.subscriberCount == 0, "no subscription outlives the unsubscribe")
        await h.shutdown()
    }

    func pollAnswer(_ h: ServiceHarness, _ provider: NSXPCConnection, _ id: String) async -> String? {
        do {
            _ = try await h.providerCall(provider) { $0.poll(flowID: id, withReply: $1) }
            return nil
        } catch { return (error as? ServiceReplyError)?.wire ?? "\(error)" }
    }

    func respondAnswer(_ h: ServiceHarness, _ agent: NSXPCConnection, token: String) async throws -> String? {
        do {
            _ = try await h.agentCall(agent) { $0.respond(token: token, action: "allow", withReply: $1) }
            return nil
        } catch { return (error as? ServiceReplyError)?.wire }
    }
}
