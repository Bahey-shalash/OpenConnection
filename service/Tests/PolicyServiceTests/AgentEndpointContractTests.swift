import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService

/// The agent role over real code-pinned anonymous XPC: what is delivered where, what a pinned user who is not a writer may read,
/// the optional calls, canonical identifiers, the origin gate on the RPC wiring, and change subscriptions.
final class AgentEndpointContractTests: XCTestCase, @unchecked Sendable {
    override class func setUp() {
        super.setUp()
        ResponsibleAttribution.setLookupForTesting { _ in nil }
    }
    private var me: UInt32 { geteuid() }

    /// Sends one call and reports whether its reply block ran (true) or the connection failed first (false).
    private func delivered(_ connection: NSXPCConnection, timeout: TimeInterval = 5, _ send: @escaping (AnyObject, @escaping @Sendable () -> Void) -> Void)
        async -> Bool
    {
        let box = LockedBox<Bool?>(nil)
        let done = expectation(description: "reply or failure")
        done.assertForOverFulfill = false
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
            box.mutate { if $0 == nil { $0 = false } }
            done.fulfill()
        }
        send(proxy as AnyObject) {
            box.mutate { if $0 == nil { $0 = true } }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: timeout)
        return box.value ?? false
    }

    /// Pins invariants.md X01: a call of one role is not delivered on another role's listener.
    func testCallsOfOneRoleAreNotDeliveredOnAnother() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let providerAsAgent = h.connect(h.providerServer.listener.endpoint, AgentRPC.self)
        let legacy = await delivered(providerAsAgent) { proxy, done in (proxy as? AgentRPC)?.prompts { _, _ in done() } }
        XCTAssertFalse(legacy, "an agent call on the provider listener")
        let agentAsProvider = h.connect(h.agentServer.listener.endpoint, ProviderRPC.self)
        let flowCall = await delivered(agentAsProvider) { proxy, done in (proxy as? ProviderRPC)?.evaluate(payload: Data("{}".utf8)) { _, _ in done() } }
        XCTAssertFalse(flowCall, "a provider call on the agent listener")
        let lifecycle = AuthenticatedLifecycleListener(listener: .anonymous(), pin: h.pin, tracker: ProcessLifecycleTracker())
        lifecycle.activate()
        defer { lifecycle.invalidate() }
        let lifecycleAsProvider = h.connect(lifecycle.listener.endpoint, ProviderRPC.self)
        let providerOnLifecycle = await delivered(lifecycleAsProvider) { proxy, done in
            (proxy as? ProviderRPC)?.evaluate(payload: Data("{}".utf8)) { _, _ in done() }
        }
        XCTAssertFalse(providerOnLifecycle, "a provider call on the lifecycle listener")
        let lifecycleAsAgent = h.connect(lifecycle.listener.endpoint, AgentRPC.self)
        let agentOnLifecycle = await delivered(lifecycleAsAgent) { proxy, done in (proxy as? AgentRPC)?.configurationRevisions { _, _ in done() } }
        XCTAssertFalse(agentOnLifecycle, "an agent call on the lifecycle listener")
        // The lifecycle role's own call is delivered on its listener.
        let own = h.connect(lifecycle.listener.endpoint, LifecycleRPC.self)
        let ready = await delivered(own) { proxy, done in (proxy as? LifecycleRPC)?.ready { _ in done() } }
        XCTAssertTrue(ready)
        await h.shutdown()
    }

    /// Pins invariants.md X14: every optional call, and every call that needs a subsystem, answers `unavailable` without it.
    func testOptionalAndSubsystemCallsAnswerUnavailable() async throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        let server = AuthenticatedAgentListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])))
        server.activate()
        defer { server.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: server.listener.endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentRPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let empty = Data("{}".utf8)
        let geoQuery = try ConfigurationWire.encoder.encode(TrafficGeoSummaryQuery())
        let schedule = try ConfigurationWire.encoder.encode(SubscriptionScheduleChange(id: "x", updateIntervalSeconds: 3600))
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
            let answer = LockedBox<String?>(nil)
            let done = expectation(description: name)
            done.assertForOverFulfill = false
            let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { _ in done.fulfill() } as? AgentRPC)
            send(proxy) { data, error in
                XCTAssertNil(data, name)
                answer.set(error)
                done.fulfill()
            }
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual(answer.value, "unavailable", name)
        }
    }

    /// Pins invariants.md X22: a pinned user who is not a writer may make every read.
    func testEveryReadWorksForAPinnedUserWhoIsNotAWriter() async throws {
        let guardian = ApplicationIdentityGuard(store: try await CodeRequirementStore())
        let h = try await ServiceHarness.make(
            writers: [me &+ 1], subscriptions: FakeSubscriptions(), identityGuard: guardian, dns: DNSTelemetryHub())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent(receiver: ChangeRecorder())
        let top = try ConfigurationWire.encoder.encode(TrafficTopQuery(dimension: .process))
        let series = try ConfigurationWire.encoder.encode(TrafficSeriesQuery(from: 1_800_000_000, to: 1_800_000_600, step: 60))
        let connections = try ConfigurationWire.encoder.encode(TrafficConnectionsQuery())
        let geo = try ConfigurationWire.encoder.encode(TrafficGeoSummaryQuery())
        let filter = try ConfigurationWire.encoder.encode(DNSLogFilter())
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
            ("subscribeToChanges", { $0.subscribeToChanges(withReply: $1) })
        ]
        for (name, send) in reads {
            do { _ = try await h.agentCall(agent, send) } catch { XCTFail("\(name): \(error)") }
        }
        // A write from the same connection is refused, so the reads above did not pass by accident.
        let write = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        do {
            _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: write, withReply: $1) }
            XCTFail("a non-writer changed the mode")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .unauthorized) }
        await h.shutdown()
    }

    /// Pins invariants.md X24 (decision pending): with no writer list every pinned user is an administrator.
    func testWithoutAWriterListEveryPinnedUserIsAnAdministrator() async throws {
        let h = try await ServiceHarness.make(writers: nil)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let change = try ConfigurationWire.encoder.encode(ConfigurationChange(expectedRevision: 1, operations: [.setOperationMode(.silentDeny)]))
        let result = try await h.agentDecode(ConfigurationChangeResult.self, agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        XCTAssertEqual(result.effectiveMode, .silentDeny, "an administrator-only operation")
        let settings = try ConfigurationWire.encoder.encode(SettingsChange(expectedRevision: 0, data: Data("{}".utf8)))
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: settings, withReply: $1) }
        await h.shutdown()
    }

    /// Pins invariants.md X16: lower-case flow IDs are refused on every flow call.
    func testIdentifiersMustBeCanonical() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow", action: .allow)])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let admitted = try await h.admit(provider, address: "192.0.2.10")
        let upper = admitted.id.uuidString
        let lower = upper.lowercased()
        XCTAssertNotEqual(upper, lower)
        let pollLower = await pollAnswer(h, provider, lower)
        XCTAssertEqual(pollLower, "Invalid flow identifier")
        let pollUpper = await pollAnswer(h, provider, upper)
        XCTAssertNil(pollUpper)
        let retireLower = try await h.providerCall(provider) { proxy, reply in proxy.retire(flowID: lower) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(retireLower, Data([0]))
        let hideLower = try await h.agentCall(agent) { proxy, reply in proxy.hide(flowID: lower) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(hideLower, Data([0]))
        let request = try ConfigurationWire.encoder.encode(HideRequest(flowIDs: [lower]))
        do {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: request, withReply: $1) }
            XCTFail("a lower-case flow ID was accepted")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .invalid("Flow IDs must be canonical UUIDs")) }
        let tooMany = try ConfigurationWire.encoder.encode(HideRequest(flowIDs: Array(repeating: upper, count: 10_001)))
        do {
            _ = try await h.agentCall(agent) { $0.hideConnections(payload: tooMany, withReply: $1) }
            XCTFail("more than 10,000 IDs were accepted")
        } catch { XCTAssertEqual(error as? ServiceReplyError, .invalid("Flow IDs must be canonical UUIDs")) }
        let respond = try await respondAnswer(h, agent, token: "not-a-uuid")
        XCTAssertEqual(respond, "Invalid response")
        let retireUpper = try await h.providerCall(provider) { proxy, reply in proxy.retire(flowID: upper) { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(retireUpper, Data([1]))
        await h.shutdown()
    }
    private func pollAnswer(_ h: ServiceHarness, _ provider: NSXPCConnection, _ id: String) async -> String? {
        do {
            _ = try await h.providerCall(provider) { $0.poll(flowID: id, withReply: $1) }
            return nil
        } catch { return (error as? ServiceReplyError)?.wire ?? "\(error)" }
    }
    private func respondAnswer(_ h: ServiceHarness, _ agent: NSXPCConnection, token: String) async throws -> String? {
        do {
            _ = try await h.agentCall(agent) { $0.respond(token: token, action: "allow", withReply: $1) }
            return nil
        } catch { return (error as? ServiceReplyError)?.wire }
    }

    /// Pins invariants.md X26: log-level and subscription writes from a terminal need "Allow access via Terminal", administrators included.
    func testLogLevelAndSubscriptionWritesFromATerminalNeedTheSetting() async throws {
        let h = try await ServiceHarness.make(writers: nil, origin: .terminal, subscriptions: FakeSubscriptions())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let level = try ConfigurationWire.encoder.encode(LogCategoryChange(name: "policy", level: .info))
        let add = try ConfigurationWire.encoder.encode(SubscriptionDescriptor(id: "l", url: "https://lists.example/l.txt", kind: .blocklist, groupID: "l"))
        for (name, send) in [
            (
                "setLogCategory",
                { (proxy: any AgentRPC, reply: @escaping @Sendable (Data?, String?) -> Void) in proxy.setLogCategory(payload: level, withReply: reply) }
            ),
            ("logCategories", { $0.logCategories(withReply: $1) }), ("addSubscription", { $0.addSubscription(payload: add, withReply: $1) })
        ] as [(String, (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void)] {
            do {
                _ = try await h.agentCall(agent, send)
                XCTFail("\(name) from a terminal")
            } catch { XCTAssertEqual(error as? ServiceReplyError, .unauthorized, name) }
        }
        let current = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: current, data: Data(#"{"settings":{"security":{"allowTerminalAccess":true}}}"#.utf8)))
        _ = try await h.agentCall(agent) { $0.addSubscription(payload: add, withReply: $1) }
        _ = try await h.agentCall(agent) { $0.logCategories(withReply: $1) }
        await h.shutdown()
    }

    /// Pins invariants.md X27: `ruleUsage` merges every user for an administrator even while "Hide my connections" is on (the default).
    func testRuleUsageForAnAdministratorIgnoresTheHideSetting() async throws {
        let h = try await ServiceHarness.make(writers: nil)
        defer { Task { await h.shutdown() } }
        let hidden = await h.configuration.enforcedSettings().hideConnectionsFromOtherUsers
        XCTAssertTrue(hidden)
        h.hub.recordRuleMatch(ruleID: "r1", userID: me)
        h.hub.recordRuleMatch(ruleID: "r1", userID: me &+ 1)
        await h.hub.drain()
        let usage = try await h.agentDecode([RuleUsageEntry].self, h.connectAgent()) { $0.ruleUsage(withReply: $1) }
        XCTAssertEqual(usage.first { $0.ruleID == "r1" }?.matchCount, 2)
        await h.shutdown()
    }

    /// Pins invariants.md X28 and X31 (BUG-SVC-09): a connection holds at most one change subscription.
    func testAConnectionHoldsOneChangeSubscription() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let recorder = ChangeRecorder()
        let agent = h.connectAgent(receiver: recorder)
        let first = try await h.agentDecode(ChangeNotification.self, agent) { $0.subscribeToChanges(withReply: $1) }
        XCTAssertEqual(first.sequence, 0)
        XCTAssertEqual(first.kinds, [])
        _ = try await h.agentCall(agent) { $0.subscribeToChanges(withReply: $1) }
        XCTAssertEqual(h.changes.subscriberCount, 1, "subscribing again replaces the earlier subscription")
        // Many subscribes without waiting for the replies. Each one replaces the earlier subscription under one lock, so the count is
        // one whatever order they run in (BUG-SVC-09).
        let replies = expectation(description: "every subscribe answered")
        replies.expectedFulfillmentCount = 40
        let proxy = try XCTUnwrap(agent.remoteObjectProxyWithErrorHandler { _ in } as? AgentRPC)
        for _ in 0..<40 { proxy.subscribeToChanges { _, _ in replies.fulfill() } }
        await fulfillment(of: [replies], timeout: 10)
        XCTAssertEqual(h.changes.subscriberCount, 1, "concurrent subscribes leave exactly one subscription")
        let unsubscribed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromChanges { reply(Data([$0 ? 1 : 0]), nil) } }
        XCTAssertEqual(unsubscribed, Data([1]))
        XCTAssertEqual(h.changes.subscriberCount, 0, "no subscription outlives the unsubscribe")
        await h.shutdown()
    }

    /// Pins invariants.md X31 (BUG-SVC-09) for the DNS subscription: concurrent subscribes leave one, and an unsubscribe removes it.
    func testAConnectionHoldsOneDNSSubscription() async throws {
        let dns = DNSTelemetryHub()
        let h = try await ServiceHarness.make(dns: dns)
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent(receiver: ChangeRecorder())
        let payload = try ConfigurationWire.encoder.encode(DNSSubscription())
        let replies = expectation(description: "every subscribe answered")
        replies.expectedFulfillmentCount = 40
        let proxy = try XCTUnwrap(agent.remoteObjectProxyWithErrorHandler { _ in } as? AgentRPC)
        for _ in 0..<40 { proxy.subscribeToDNS?(payload: payload) { _, _ in replies.fulfill() } }
        await fulfillment(of: [replies], timeout: 10)
        XCTAssertEqual(dns.subscriberCount, 1, "concurrent subscribes leave exactly one subscription")
        let unsubscribed = try await h.agentCall(agent) { proxy, reply in proxy.unsubscribeFromDNS?(withReply: { reply(Data([$0 ? 1 : 0]), nil) }) }
        XCTAssertEqual(unsubscribed, Data([1]))
        XCTAssertEqual(dns.subscriberCount, 0, "no subscription outlives the unsubscribe")
        await h.shutdown()
    }
}
