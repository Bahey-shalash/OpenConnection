import Foundation
import PolicyCore
import PolicyWire
import PolicyWireTestSupport
import SharedTestSupport
import Testing

@testable import PolicyService

/// What the app, the command line tool, the filter and the DNS proxy send runs as root here. However a message is damaged, and whatever
/// numbers it carries, the service answers or refuses it, goes on, and can read again what it stored.
@Suite(.tags(.integration))
struct DamagedPayloadsIntegrationTests {
    private typealias Reply = @Sendable (Data?, String?) -> Void
    /// One call: its name, a message it accepts, and how it is sent.
    private struct Call {
        let name: String
        let sample: (Now) throws -> Data
        let send: (any AgentRPC, Data, @escaping Reply) -> Void
        init(_ name: String, _ sample: @escaping (Now) throws -> any Encodable, _ send: @escaping (any AgentRPC, Data, @escaping Reply) -> Void) {
            self.name = name
            self.sample = { try WireCoding.encoder.encode(sample($0)) }
            self.send = send
        }
    }
    /// What a message has to name to be accepted now.
    private struct Now {
        var revisions: ConfigurationRevisions
        var prompt: UUID
    }

    private static let start: Int64 = 1_800_000_000
    private static var reads: [Call] {
        [
            Call("trafficTop", { _ in TrafficTopQuery(dimension: .process) }) { $0.trafficTop(payload: $1, withReply: $2) },
            Call("trafficSeries", { _ in TrafficSeriesQuery(from: start, to: start + 600, step: 60) }) { $0.trafficSeries(payload: $1, withReply: $2) },
            Call(
                "trafficConnections",
                { _ in
                    var query = TrafficConnectionsQuery()
                    (query.seenSince, query.seenUntil, query.minTotalBytes, query.hostContains) = (start, start + 60, 1, "example")
                    return query
                }
            ) { $0.trafficConnections(payload: $1, withReply: $2) },
            Call("trafficGeoSummary", { _ in TrafficGeoSummaryQuery() }) { $0.trafficGeoSummary?(payload: $1, withReply: $2) },
            Call(
                "trafficDestinations",
                { _ in
                    var query = TrafficDestinationsQuery()
                    (query.windowSeconds, query.process) = (3_600, "/usr/bin/curl")
                    return query
                }
            ) { $0.trafficDestinations?(payload: $1, withReply: $2) },
            Call("trafficNewActivity", { _ in TrafficNewActivityQuery(process: "/usr/bin/curl", sinceUpdate: false) }) {
                $0.trafficNewActivity?(payload: $1, withReply: $2)
            },
            Call("explain", { _ in ExplainRequest(host: "example.com", address: "192.0.2.1", process: ProcessIdentity(path: "/usr/bin/curl")) }) {
                $0.explain?(payload: $1, withReply: $2)
            },
            Call(
                "dnsLog",
                { _ in
                    var filter = DNSLogFilter()
                    (filter.afterSequence, filter.since, filter.until, filter.nameContains) = (0, WireGoldenFixtures.date, WireGoldenFixtures.later, "e")
                    return filter
                }
            ) { $0.dnsLog?(payload: $1, limit: 100, withReply: $2) },
            Call("subscribeToDNS", { _ in DNSSubscription() }) { $0.subscribeToDNS?(payload: $1, withReply: $2) },
            Call("blocklistEntries", { BlocklistEntriesRequest(groupID: "names", revision: $0.revisions.revision, start: 0) }) {
                $0.blocklistEntries?(payload: $1, withReply: $2)
            },
            Call("seenPrograms", { _ in SeenProgramsQuery(known: UUID()) }) { $0.seenPrograms?(payload: $1, withReply: $2) }
        ]
    }
    private static var policyWrites: [Call] {
        [
            Call(
                "updateConfiguration",
                {
                    ConfigurationChange(
                        expectedRevision: $0.revisions.revision,
                        operations: [
                            .upsertGroup(RuleGroup(id: "group-1", name: "List")), .upsertRule(WireGoldenFixtures.rule),
                            .setRuleEnabled(id: "rule-1", enabled: false),
                            .upsertProfile(Profile(id: "work", name: "Work", mode: .interactive, priority: 2, networks: [NetworkMatch(wifiSSID: "Office")])),
                            .setOperationMode(.interactive)
                        ])
                }
            ) { $0.updateConfiguration(payload: $1, withReply: $2) },
            Call(
                "replaceNameList",
                { ConfigurationChange(expectedRevision: $0.revisions.revision, operations: [.replaceNameList(group: names, names: ["a.example"])]) }
            ) {
                $0.updateConfiguration(payload: $1, withReply: $2)
            },
            Call("proposeRule", { _ in RuleProposal(action: .deny, host: "example.com", port: 443, transport: .tcp, process: .init(path: "/usr/bin/curl")) }) {
                $0.proposeRule?(payload: $1, withReply: $2)
            },
            Call("setActiveProfile", { _ in ActiveProfileChange(profileID: "work") }) { $0.setActiveProfile(payload: $1, withReply: $2) },
            Call("releaseProfile", { _ in ActiveProfileChange.release }) { $0.setActiveProfile(payload: $1, withReply: $2) },
            Call("setFocus", { _ in FocusChange(FocusChoice(profileID: "work"), at: 1) }) {
                $0.setFocus?(payload: $1, withReply: $2)
            },
            Call("respondWithRule", { PromptReply(token: $0.prompt, action: .allow, rule: WireGoldenFixtures.rule) }) {
                $0.respondWithRule(payload: $1, withReply: $2)
            },
            Call("cancelPrompt", { PromptCancelRequest(token: $0.prompt, includeOtherTerminatedOfSameExecutable: true) }) {
                $0.cancelPrompt(payload: $1, withReply: $2)
            },
            Call("resolveIdentityChange", { IdentityChangeReply(token: $0.prompt, action: .acceptModification) }) {
                $0.resolveIdentityChange(payload: $1, withReply: $2)
            }
        ]
    }
    private static var otherWrites: [Call] {
        [
            Call("removeCodeRequirement", { _ in CodeRequirementRemoval(key: "/usr/bin/curl") }) { $0.removeCodeRequirement(payload: $1, withReply: $2) },
            Call("hideConnections", { _ in HideRequest(flowIDs: [WireGoldenFixtures.flowUUID.uuidString]) }) { $0.hideConnections(payload: $1, withReply: $2) },
            Call("eraseHistory", { _ in EraseHistoryRequest(includeRuleUsage: true) }) { $0.eraseHistory?(payload: $1, withReply: $2) },
            Call("addSubscription", { _ in WireGoldenFixtures.descriptor }) { $0.addSubscription(payload: $1, withReply: $2) },
            Call("setSubscriptionSchedule", { _ in SubscriptionScheduleChange(id: "list-1", updateIntervalSeconds: 7_200) }) {
                $0.setSubscriptionSchedule?(payload: $1, withReply: $2)
            },
            Call("setSubscriptionActive", { _ in SubscriptionActivation(id: "list-1", active: true) }) { $0.setSubscriptionActive(payload: $1, withReply: $2) },
            Call("updateSubscription", { _ in SubscriptionUpdateRequest(id: "list-1") }) { $0.updateSubscription(payload: $1, withReply: $2) },
            Call("removeSubscription", { _ in SubscriptionRemoval(id: "list-1") }) { $0.removeSubscription(payload: $1, withReply: $2) }
        ]
    }
    private static let names = RuleGroup(id: "names", isBlocklist: true, name: "Names")

    @Test("damaged messages of the app and the command line tool never stop the service, nor what it stored from loading")
    func agentMessages() async throws {
        let h = try await ServiceHarness.make(profiles: [Profile(id: "work", name: "Work")], subscriptions: FakeSubscriptions(), dns: DNSTelemetryHub())
        let (agent, provider) = (h.connectAgent(), h.connectProvider())
        var answered: [String: Int] = [:]
        let calls = Self.reads + Self.policyWrites + Self.otherWrites
        for (round, var input) in DamagedInput.inputs(1_500).enumerated() {
            if round % 25 == 0 { _ = try? await h.admit(provider, address: "198.51.100.\(round % 250)") }
            let now = Now(revisions: await h.configuration.revisions(), prompt: (try? await h.prompts(agent))?.first?.token ?? UUID())
            let call = calls[round % calls.count]
            let sample = try call.sample(now)
            // By turns through the calls, so that each gets both kinds however many there are.
            let payload = round / calls.count % 5 == 0 ? input.make(from: [sample], garbage: false) : input.message(from: sample)
            let reply = await agentReply(agent) { call.send($0, payload, $1) }
            try #require(reply != nil, "\(call.name) got no answer in round \(round)")
            if reply?.data != nil { answered[call.name, default: 0] += 1 }
        }
        #expect(answered.count > calls.count * 3 / 4, "most calls got messages they could use: \(answered)")
        try await h.barrier(agent)
        let revision = await h.configuration.revisions().revision
        await h.shutdown()
        let again = try await ServiceHarness.make(restarting: h)
        #expect(await again.configuration.revisions().revision == revision)
        await again.shutdown()
    }

    @Test("damaged settings never stop the service, nor what it stored from loading")
    func settings() async throws {
        let h = try await ServiceHarness.make()
        let agent = h.connectAgent()
        let sample = Data(
            (#"{"schema":1,"settings":{"security":{"allowTerminalAccess":true,"programAccess":["changeRules"],"programAccessUntil":1800000000},"#
                + #""monitor":{"additionalLocalRanges":["203.0.113.0/24"],"recordHistory":true},"alert":{"timeoutEnabled":true,"timeoutAction":"allow","#
                + #""timeoutSeconds":30},"dns":{"dnsBlocking":true},"dnsProxy":"{\"schema\":1}","general":{"filterEnabled":true,"filterFailMode":"allow"},"#
                + #""profiles":{"automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"p","rememberedNetworks":"#
                + #"[{"network":{"wifiSSID":"Office"},"action":"nothing"}]}}}"#).utf8)
        var stored = 0
        for var input in DamagedInput.inputs(400) {
            let change = SettingsChange(expectedRevision: await h.configuration.revisions().settingsRevision, data: input.message(from: sample))
            let payload = try WireCoding.encoder.encode(change)
            let reply = await agentReply(agent) { $0.updateSettings(payload: payload, withReply: $1) }
            try #require(reply != nil)
            if reply?.data != nil { stored += 1 }
        }
        #expect(stored > 100)
        let revision = await h.configuration.revisions().settingsRevision
        await h.shutdown()
        let again = try await ServiceHarness.make(restarting: h)
        #expect(await again.configuration.revisions().settingsRevision == revision)
        await again.shutdown()
    }

    private typealias ProviderCall = (sample: Data, send: (any ProviderRPC, Data, @escaping Reply) -> Void)
    /// The calls beside a flow and its reports.
    private static func providerCalls(token: Data) throws -> [ProviderCall] {
        let query = DNSPacketFixture.query("example.com")
        let response = DNSPacketFixture.response(to: query, answers: [DNSPacketFixture.a("example.com", [192, 0, 2, 1])])
        var log = DNSLogRecord(time: Date(), name: "example.com", queryType: "A", outcome: .answered, resolverRole: .primary, responseCode: 0)
        (log.appAuditToken, log.latencyMilliseconds) = (token, 12)
        return [
            (
                try WireCoding.encoder.encode(FilterAvailabilityReport(withoutDecision: 3, overloaded: 2, denied: 1)),
                { $0.filterAvailability(payload: $1, withReply: $2) }
            ),
            (try WireCoding.encoder.encode(WireGoldenFixtures.metricsReport), { $0.sendDNSMetrics(payload: $1, withReply: $2) }),
            (try WireCoding.encoder.encode(DNSLogBatch(entries: [log, log])), { $0.sendDNSLogEntries(payload: $1, withReply: $2) }),
            (
                try WireCoding.encoder.encode(
                    DNSBlockRequest(queries: [DNSBlockQuery(name: "example.com", queryType: 1, appAuditToken: token, aliases: ["a.example"])])),
                { $0.dnsBlockDecisions(payload: $1, withReply: $2) }
            ),
            (
                try WireCoding.encoder.encode(
                    DNSObservationEnvelope(
                        appAuditToken: token, query: query, response: response, resolverHost: "9.9.9.9", resolverAddress: "9.9.9.9", resolverPort: 53,
                        resolverTransport: .udp)), { rpc, data, reply in rpc.observeDNS(payload: data) { reply($0 ? Data() : nil, nil) } }
            )
        ]
    }

    @Test("damaged messages of the filter and the DNS proxy never stop the service, nor the questions about what they reported")
    func providerMessages() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "all", action: .allow, destination: Destination(.any))], dns: DNSTelemetryHub())
        let (agent, provider) = (h.connectAgent(), h.connectProvider())
        let others = try Self.providerCalls(token: h.token)
        var accepted = 0
        for (round, var input) in DamagedInput.inputs(600).enumerated() {
            let envelope = ProviderFlowEnvelope(
                id: UUID(), sourceAppAuditToken: h.token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443, observedAt: Date()
            )
            let flow = round % 2 == 0 ? try WireCoding.encoder.encode(envelope) : input.message(from: try WireCoding.encoder.encode(envelope))
            _ = try? await h.providerCall(provider) { $0.evaluate(payload: flow, withReply: $1) }
            let report = ProviderReport(
                flowID: envelope.id, disposition: .allow, observation: TrafficObservation(sequence: 1, observedAt: Date(), sent: 10, received: 20, closed: true)
            )
            let damaged = input.message(from: try WireCoding.encoder.encode(report))
            let taken = try await h.providerCall(provider) { rpc, reply in rpc.report(payload: damaged) { reply(Data([$0 ? 1 : 0]), nil) } }
            if taken == Data([1]) { accepted += 1 }
            let other = others[round % others.count]
            let message = input.message(from: other.sample)
            _ = try? await h.providerCall(provider) { other.send($0, message, $1) }
        }
        #expect(accepted > 20, "enough reports with odd numbers were counted")
        for call in Self.reads {
            let payload = try call.sample(Now(revisions: await h.configuration.revisions(), prompt: UUID()))
            #expect(await agentReply(agent) { call.send($0, payload, $1) } != nil, "\(call.name)")
        }
        for read: (any AgentRPC, @escaping Reply) -> Void in [
            { $0.history(withReply: $1) }, { $0.trafficOverview(withReply: $1) }, { $0.dnsMetrics?(withReply: $1) }
        ] {
            #expect(await agentReply(agent, read)?.data != nil)
        }
        await h.shutdown()
    }
}
