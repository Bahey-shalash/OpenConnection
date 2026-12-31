import Clocks
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// Says which program and user stand behind an audit token, from a table a test fills.
final class FakeIdentities: DNSQueryIdentityResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [Data: DNSQueryIdentity] = [:]
    func set(_ token: Data, _ identity: DNSQueryIdentity) {
        lock.lock()
        table[token] = identity
        lock.unlock()
    }
    func identity(forAuditToken token: Data) -> DNSQueryIdentity? {
        lock.lock()
        defer { lock.unlock() }
        return table[token]
    }
}

/// DNS blocking decisions over real code-pinned anonymous XPC: one answer per query, the process the service resolves, the settings
/// and the profile that switch it off.
@Suite(.tags(.integration))
struct DNSBlockingIntegrationTests {
    private let me = geteuid()
    private let curlToken = Data(repeating: 1, count: AuditProcessIdentity.auditTokenByteCount)
    private let safariToken = Data(repeating: 2, count: AuditProcessIdentity.auditTokenByteCount)
    private let ghostToken = Data(repeating: 3, count: AuditProcessIdentity.auditTokenByteCount)

    private func deny(_ id: String, _ kind: DestinationKind, _ value: String, group: String? = nil, process: String? = nil) -> Rule {
        var rule = Rule(id: id, action: .deny, destination: Destination(kind, value))
        rule.groupID = group
        if let process { rule.process = IdentityPattern(path: process) }
        return rule
    }

    private func identities() -> FakeIdentities {
        let fake = FakeIdentities()
        fake.set(curlToken, DNSQueryIdentity(process: ProcessIdentity(path: "/usr/bin/curl", instanceID: "c"), userID: me, loginSessionID: nil))
        fake.set(
            safariToken,
            DNSQueryIdentity(process: ProcessIdentity(path: "/Applications/Safari.app/Contents/MacOS/Safari", instanceID: "s"), userID: me, loginSessionID: nil)
        )
        return fake
    }

    private func ask(_ h: ServiceHarness, _ provider: NSXPCConnection, _ queries: [(String, Data)]) async throws -> DNSBlockReply {
        let request = DNSBlockRequest(queries: queries.map { DNSBlockQuery(name: $0.0, queryType: 1, appAuditToken: $0.1) })
        let payload = try WireCoding.encoder.encode(request)
        return try WireCoding.decoder.decode(
            DNSBlockReply.self, from: try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: payload, withReply: $1) })
    }

    private let list = RuleGroup(id: "list", isBlocklist: true)

    @Test("batch answers one per query with rule and group")
    func batchAnswersOnePerQueryWithRuleAndGroup() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example", group: "list"), deny("host", .host, "ads.example")], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let reply = try await ask(
            h, provider, [("a.tracker.example", curlToken), ("ads.example", safariToken), ("fine.example", curlToken), ("x.ads.example", curlToken)])
        #expect(reply.blockingEnabled)
        #expect(
            reply.answers == [
                DNSBlockAnswer(blocked: true, ruleID: "t", groupID: "list"), DNSBlockAnswer(blocked: true, ruleID: "host", groupID: nil), .allowed, .allowed
            ])
    }

    /// Home said "Nothing was blocked" while a list stopped every ad of the day.
    @Test("a blocked lookup is in the history of the app that asked, unless a rule hides it")
    func aBlockedLookupIsInTheHistory() async throws {
        var hide = Rule(id: "hide", action: .allow)
        hide.process = IdentityPattern(path: "/usr/bin/curl")
        hide.presentation = .hideFromMonitor
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example", group: "list"), hide], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        _ = try await ask(h, h.connectProvider(), [("A.Tracker.example", safariToken), ("a.tracker.example", curlToken), ("fine.example", safariToken)])
        await h.hub.drain()
        let rows = try await h.hub.connections(userID: me, TrafficConnectionsQuery())
        #expect(rows.map(\.host) == ["a.tracker.example"])
        #expect(rows.first?.process == "/Applications/Safari.app/Contents/MacOS/Safari" && rows.first?.outcome == .denied && rows.first?.ruleID == "t")
        #expect(rows.first?.remoteAddress == nil)
    }

    /// The proxy writes an odd byte with four characters, so a name that DNS allows can be much longer here than 253.
    @Test("a name full of odd bytes is judged by its domain")
    func aNameFullOfOddBytesIsJudgedByItsDomain() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example", group: "list")], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let label = String(repeating: "\\001", count: 63)
        let provider = h.connectProvider()
        let reply = try await ask(h, provider, [("\(label).tracker.example", curlToken), ("\(label).fine.example", curlToken)])
        #expect(reply.answers.map(\.ruleID) == ["t", nil])

        let request = DNSBlockRequest(queries: [
            DNSBlockQuery(name: "shop.example", queryType: 1, appAuditToken: curlToken, aliases: ["\(label).tracker.example"])
        ])
        let payload = try WireCoding.encoder.encode(request)
        let aliased = try WireCoding.decoder.decode(
            DNSBlockReply.self, from: try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: payload, withReply: $1) })
        #expect(aliased.answers.map(\.ruleID) == ["t"])

        let impossible = Array(repeating: label, count: 5).joined(separator: ".") + ".tracker.example"
        #expect(try await ask(h, provider, [(impossible, curlToken)]).answers == [.allowed], "longer than any name on the wire")
    }

    @Test("a query with aliases is about the rules and lists that name them")
    func aQueryWithAliasesIsAboutTheRulesThatNameThem() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example", group: "list"), deny("own", .domain, "cdn.example")], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let long = String(repeating: "a", count: 254)
        let chain = (0..<DNSBlockQuery.maximumAliases).map { "edge\($0).example" }
        let listed = "a.tracker.example"
        let asked: [[String]?] = [["x.cdn.example", listed], ["x.cdn.example"], [], nil, [long, listed], chain + [listed]]
        let request = DNSBlockRequest(
            queries: asked.map { DNSBlockQuery(name: "metrics.shop.example", queryType: 1, appAuditToken: curlToken, aliases: $0) })
        let payload = try WireCoding.encoder.encode(request)
        let reply = try WireCoding.decoder.decode(
            DNSBlockReply.self, from: try await h.providerCall(h.connectProvider()) { $0.dnsBlockDecisions(payload: payload, withReply: $1) })
        #expect(reply.answers.map(\.ruleID) == ["own", "own", nil, nil, "t", nil], "names after the sixteenth and names too long to be one are not looked at")
        #expect(reply.answers.map(\.alias) == ["x.cdn.example", "x.cdn.example", nil, nil, listed, nil], "the answer says which one it was")
    }

    @Test("a rule for one program leaves the lookup alone, a rule for everyone blocks it for an unknown program too")
    func aRuleForOneProgramLeavesTheLookupAlone() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("curl-only", .domain, "social.example", process: "/usr/bin/curl"), deny("any", .domain, "x.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let asked = [("social.example", curlToken), ("social.example", safariToken), ("x.example", curlToken), ("x.example", ghostToken)]
        let reply = try await ask(h, h.connectProvider(), asked)
        #expect(reply.answers.map(\.blocked) == [false, false, true, true])
    }

    /// Which program asks still decides whether an allow for one program keeps a listed name resolving.
    @Test("process is resolved by the service from the audit token")
    func processIsResolvedByTheServiceFromTheAuditToken() async throws {
        var allow = Rule(id: "curl-all", action: .allow)
        allow.process = IdentityPattern(path: "/usr/bin/curl")
        allow.priority = 1
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example", group: "list"), allow], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let reply = try await ask(h, h.connectProvider(), [("tracker.example", curlToken), ("tracker.example", safariToken), ("tracker.example", ghostToken)])
        #expect(reply.answers.map(\.blocked) == [false, true, false], "an unknown program may be the allowed one, so the filter decides")
    }

    @Test("the real audit token resolution matches the filter identity")
    func realAuditTokenResolutionMatchesTheFilterIdentity() async throws {
        // Production resolver (TrustedFlowResolver) on this test process's own token.
        let h = try await ServiceHarness.make(rules: [])
        defer { Task { await h.shutdown() } }
        let live = TrustedDNSQueryIdentityResolver(resolver: .ownProcess, clock: SystemClock())
        let resolved = try #require(live.identity(forAuditToken: h.token))
        #expect(resolved.userID == me)
        #expect(resolved.process.path.hasPrefix("/"))
        #expect(live.identity(forAuditToken: Data(repeating: 0, count: 3)) == nil)
        var allow = Rule(id: "mine", action: .allow)
        allow.process = IdentityPattern(path: resolved.process.path)
        allow.priority = 1
        let scoped = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example", group: "list"), allow], groups: [list])
        defer { Task { await scoped.shutdown() } }
        let reply = try await ask(scoped, scoped.connectProvider(), [("tracker.example", scoped.token)])
        #expect(reply.answers.map(\.blocked) == [false], "the allow for this very program was found")
    }

    @Test("allow rule keeps a name resolvable")
    func allowRuleKeepsANameResolvable() async throws {
        var allow = Rule(id: "ok", action: .allow, destination: Destination(.host, "ok.tracker.example"))
        allow.process = IdentityPattern(path: "/usr/bin/curl")
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example", group: "list"), allow], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let reply = try await ask(h, h.connectProvider(), [("ok.tracker.example", safariToken), ("other.tracker.example", safariToken)])
        #expect(reply.answers.map(\.blocked) == [false, true])
    }

    @Test("setting off disables blocking and on restores it")
    func settingOffDisablesBlockingAndOnRestoresIt() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        func apply(_ json: String) async throws {
            let current = await h.configuration.settings()
            _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: Data(json.utf8)))
        }
        let initial = try await ask(h, provider, [("tracker.example", curlToken)])
        #expect(initial.answers.map(\.blocked) == [true], "on by default")
        try await apply(#"{"schema":1,"settings":{"dns":{"dnsBlocking":false}}}"#)
        let off = try await ask(h, provider, [("tracker.example", curlToken)])
        #expect(!off.blockingEnabled)
        #expect(off.answers == [.allowed])
        try await apply(#"{"schema":1,"settings":{"dns":{"dnsBlocking":true}}}"#)
        let on = try await ask(h, provider, [("tracker.example", curlToken)])
        #expect(on.blockingEnabled)
        #expect(on.answers.map(\.blocked) == [true])
    }

    @Test("the answer to metrics changes with the policy and the switch, and only then")
    func aPolicyChangeShowsInTheMetricsAnswer() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example")], profiles: [Profile(id: "work", name: "Work")], dns: DNSTelemetryHub(),
            queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let report = try WireCoding.encoder.encode(DNSMetricsReport(summaryMetrics: DNSSummaryMetrics(creationDate: Date())))
        func revision() async throws -> String {
            let ack = try await h.providerCall(provider) { $0.sendDNSMetrics(payload: report, withReply: $1) }
            return try #require(try WireCoding.decoder.decode(DNSTelemetryAck.self, from: ack).blockingRevision)
        }
        let first = try await revision()
        #expect(try await revision() == first)
        _ = try await h.configuration.setActiveProfile("work")
        let second = try await revision()
        #expect(second != first)
        let settings = await h.configuration.settings()
        let off = Data(#"{"schema":1,"settings":{"dns":{"dnsBlocking":false}}}"#.utf8)
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: settings.revision, data: off))
        #expect(try await revision() != second)
    }

    @Test("profile switch rebuilds the matcher")
    func profileSwitchRebuildsTheMatcher() async throws {
        var group = list
        group.disabledInProfiles = ["work"]
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "telemetry.example", group: "list")], groups: [group], profiles: [Profile(id: "work", name: "Work")],
            queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let before = try await ask(h, provider, [("telemetry.example", curlToken)])
        #expect(before.answers.map(\.blocked) == [true])
        _ = try await h.configuration.setActiveProfile("work")
        let during = try await ask(h, provider, [("telemetry.example", curlToken)])
        #expect(during.answers.map(\.blocked) == [false], "a group switched off for the active profile does not block")
        _ = try await h.configuration.setActiveProfile(nil)
        let after = try await ask(h, provider, [("telemetry.example", curlToken)])
        #expect(after.answers.map(\.blocked) == [true])
    }

    @Test("blocked queries count in the rule usage")
    func blockedQueriesCountInTheRuleUsage() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        _ = try await ask(h, provider, [("a.tracker.example", curlToken), ("b.tracker.example", curlToken), ("fine.example", curlToken)])
        await h.hub.drain()
        let usage = try await h.hub.ruleUsage()
        #expect(usage.map(\.ruleID) == ["t"])
        #expect(usage.first?.matchCount == 2)
    }

    @Test("malformed and oversized requests are refused")
    func malformedAndOversizedRequestsAreRefused() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        await #expect(throws: ServiceReplyError.invalid("Malformed block request")) {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: Data("nope".utf8), withReply: $1) }
        }
        let empty = try WireCoding.encoder.encode(DNSBlockRequest(queries: []))
        await #expect(throws: ServiceReplyError.invalid("Query count")) {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: empty, withReply: $1) }
        }
        let many = try WireCoding.encoder.encode(
            DNSBlockRequest(
                queries: Array(repeating: DNSBlockQuery(name: "a.example", queryType: 1, appAuditToken: curlToken), count: DNSBlockRequest.maximumQueries + 1)))
        await #expect(throws: ServiceReplyError.invalid("Query count")) {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: many, withReply: $1) }
        }
        // A name longer than a DNS name is never blocked, however the rules read.
        let long = String(repeating: "a", count: 300) + ".tracker.example"
        let reply = try await ask(h, provider, [(long, curlToken), ("", curlToken)])
        #expect(reply.answers == [.allowed, .allowed])
    }
}
