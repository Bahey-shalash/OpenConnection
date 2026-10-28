import XCTest
import Foundation
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService

private final class FakeIdentities: DNSQueryIdentityResolving, @unchecked Sendable {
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

final class DNSBlockingTests: XCTestCase, @unchecked Sendable {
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
        let payload = try ConfigurationWire.encoder.encode(request)
        return try ConfigurationWire.decoder.decode(
            DNSBlockReply.self, from: try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: payload, withReply: $1) })
    }
    private let list = RuleGroup(id: "list", isBlocklist: true)

    func testBatchAnswersOnePerQueryWithRuleAndGroup() async throws {
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "tracker.example", group: "list"), deny("host", .host, "ads.example")], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let reply = try await ask(
            h, provider, [("a.tracker.example", curlToken), ("ads.example", safariToken), ("fine.example", curlToken), ("x.ads.example", curlToken)])
        XCTAssertTrue(reply.blockingEnabled)
        XCTAssertEqual(
            reply.answers,
            [DNSBlockAnswer(blocked: true, ruleID: "t", groupID: "list"), DNSBlockAnswer(blocked: true, ruleID: "host", groupID: nil), .allowed, .allowed])
    }

    func testProcessIsResolvedByTheServiceFromTheAuditToken() async throws {
        let h = try await ServiceHarness.make(rules: [deny("curl-only", .domain, "social.example", process: "/usr/bin/curl")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let reply = try await ask(h, provider, [("social.example", curlToken), ("social.example", safariToken), ("social.example", ghostToken)])
        XCTAssertEqual(
            reply.answers.map(\.blocked), [true, false, false], "an unresolvable token is an unknown process: a rule naming a process does not apply")
        let unscoped = try await ServiceHarness.make(rules: [deny("any", .domain, "x.example")], queryIdentity: identities())
        defer { Task { await unscoped.shutdown() } }
        let again = try await ask(unscoped, unscoped.connectProvider(), [("x.example", ghostToken)])
        XCTAssertEqual(again.answers.map(\.blocked), [true])
    }

    func testRealAuditTokenResolutionMatchesTheFilterIdentity() async throws {
        // Production resolver (TrustedFlowResolver) on this test process's own token.
        let h = try await ServiceHarness.make(rules: [])
        defer { Task { await h.shutdown() } }
        let resolved = try XCTUnwrap(TrustedDNSQueryIdentityResolver().identity(forAuditToken: h.token))
        XCTAssertEqual(resolved.userID, me)
        XCTAssertTrue(resolved.process.path.hasPrefix("/"))
        XCTAssertNil(TrustedDNSQueryIdentityResolver().identity(forAuditToken: Data(repeating: 0, count: 3)))
        let scoped = try await ServiceHarness.make(rules: [deny("mine", .domain, "mine.example", process: resolved.process.path)])
        defer { Task { await scoped.shutdown() } }
        let reply = try await ask(scoped, scoped.connectProvider(), [("mine.example", scoped.token)])
        XCTAssertEqual(reply.answers.first?.ruleID, "mine")
    }

    func testAllowRuleKeepsANameResolvable() async throws {
        var allow = Rule(id: "ok", action: .allow, destination: Destination(.host, "ok.tracker.example"))
        allow.process = IdentityPattern(path: "/usr/bin/curl")
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example", group: "list"), allow], groups: [list], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let reply = try await ask(h, h.connectProvider(), [("ok.tracker.example", safariToken), ("other.tracker.example", safariToken)])
        XCTAssertEqual(reply.answers.map(\.blocked), [false, true])
    }

    func testSettingOffDisablesBlockingAndOnRestoresIt() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        func apply(_ json: String) async throws {
            let current = await h.configuration.settings()
            _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: current.revision, data: Data(json.utf8)))
        }
        let initial = try await ask(h, provider, [("tracker.example", curlToken)])
        XCTAssertEqual(initial.answers.map(\.blocked), [true], "on by default")
        try await apply(#"{"schema":1,"settings":{"dns":{"dnsBlocking":false}}}"#)
        let off = try await ask(h, provider, [("tracker.example", curlToken)])
        XCTAssertFalse(off.blockingEnabled)
        XCTAssertEqual(off.answers, [.allowed])
        try await apply(#"{"schema":1,"settings":{"dns":{"dnsBlocking":true}}}"#)
        let on = try await ask(h, provider, [("tracker.example", curlToken)])
        XCTAssertTrue(on.blockingEnabled)
        XCTAssertEqual(on.answers.map(\.blocked), [true])
    }

    func testProfileSwitchRebuildsTheMatcher() async throws {
        var group = list
        group.disabledInProfiles = ["work"]
        let h = try await ServiceHarness.make(
            rules: [deny("t", .domain, "telemetry.example", group: "list")], groups: [group], profiles: [Profile(id: "work", name: "Work")],
            queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let before = try await ask(h, provider, [("telemetry.example", curlToken)])
        XCTAssertEqual(before.answers.map(\.blocked), [true])
        _ = try await h.configuration.setActiveProfile("work")
        let during = try await ask(h, provider, [("telemetry.example", curlToken)])
        XCTAssertEqual(during.answers.map(\.blocked), [false], "a group switched off for the active profile does not block")
        _ = try await h.configuration.setActiveProfile(nil)
        let after = try await ask(h, provider, [("telemetry.example", curlToken)])
        XCTAssertEqual(after.answers.map(\.blocked), [true])
    }

    func testBlockedQueriesCountInTheRuleUsage() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        _ = try await ask(h, provider, [("a.tracker.example", curlToken), ("b.tracker.example", curlToken), ("fine.example", curlToken)])
        await h.hub.drain()
        let usage = try await h.hub.ruleUsage()
        XCTAssertEqual(usage.map(\.ruleID), ["t"])
        XCTAssertEqual(usage.first?.matchCount, 2)
    }

    func testMalformedAndOversizedRequestsAreRefused() async throws {
        let h = try await ServiceHarness.make(rules: [deny("t", .domain, "tracker.example")], queryIdentity: identities())
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        do {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: Data("nope".utf8), withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Malformed block request")) }
        let empty = try ConfigurationWire.encoder.encode(DNSBlockRequest(queries: []))
        do {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: empty, withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Query count")) }
        let many = try ConfigurationWire.encoder.encode(
            DNSBlockRequest(
                queries: Array(repeating: DNSBlockQuery(name: "a.example", queryType: 1, appAuditToken: curlToken), count: DNSBlockRequest.maximumQueries + 1)))
        do {
            _ = try await h.providerCall(provider) { $0.dnsBlockDecisions(payload: many, withReply: $1) }
            XCTFail()
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .invalid("Query count")) }
        // A name longer than a DNS name is never blocked, however the rules read.
        let long = String(repeating: "a", count: 300) + ".tracker.example"
        let reply = try await ask(h, provider, [(long, curlToken), ("", curlToken)])
        XCTAssertEqual(reply.answers, [.allowed, .allowed])
    }

    // MARK: settings and wire compatibility

    func testDnsBlockingSettingDefaultsOnAndReadsFromTheDnsGroup() {
        XCTAssertTrue(ServiceSettings().dnsBlocking)
        XCTAssertTrue(ServiceSettings(json: Data(#"{"schema":1,"settings":{"dns":{}}}"#.utf8)).dnsBlocking)
        XCTAssertFalse(ServiceSettings(json: Data(#"{"schema":1,"settings":{"dns":{"dnsBlocking":false}}}"#.utf8)).dnsBlocking)
        XCTAssertFalse(ServiceSettings(json: Data(#"{"dnsBlocking":false}"#.utf8)).dnsBlocking)
    }

    func testBlockedOutcomeAndNewFieldsDecodeTolerantlyBothWays() throws {
        // A log record from an older proxy has neither field.
        let old =
            #"{"time":"2026-10-28T10:00:00Z","name":"a.example","queryType":"A","outcome":"answered","resolverRole":"primary","channel":"udp","#
            + #""route":"base","usedSecondary":false}"#
        let record = try ConfigurationWire.decoder.decode(DNSLogRecord.self, from: Data(old.utf8))
        XCTAssertNil(record.ruleID)
        XCTAssertNil(record.groupID)
        // An unknown outcome from a newer writer does not fail the batch.
        let future = old.replacingOccurrences(of: "\"answered\"", with: "\"someFutureOutcome\"")
        XCTAssertEqual(try ConfigurationWire.decoder.decode(DNSLogRecord.self, from: Data(future.utf8)).outcome, .dropped)
        // The new case round-trips and is not an error.
        let blocked = DNSLogRecord(time: Date(timeIntervalSince1970: 5), name: "a.example", queryType: "A", outcome: .blocked, ruleID: "r1", groupID: "g1")
        let back = try ConfigurationWire.decoder.decode(DNSLogRecord.self, from: try ConfigurationWire.encoder.encode(blocked))
        XCTAssertEqual(back, blocked)
        XCTAssertFalse(DNSLogOutcome.blocked.isError)
        // Summary metrics from an older proxy carry no blocked count.
        let summary = DNSSummaryMetrics(creationDate: Date(timeIntervalSince1970: 1), queryCount: 3)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: ConfigurationWire.encoder.encode(summary)) as? [String: Any])
        XCTAssertNil(json["blockedCount"], "nil is omitted from the encoding")
        json.removeValue(forKey: "blockedCount")
        XCTAssertNil(try ConfigurationWire.decoder.decode(DNSSummaryMetrics.self, from: JSONSerialization.data(withJSONObject: json)).blockedCount)
        let counted = DNSSummaryMetrics(creationDate: Date(timeIntervalSince1970: 1), queryCount: 3, blockedCount: 2)
        XCTAssertEqual(try ConfigurationWire.decoder.decode(DNSSummaryMetrics.self, from: ConfigurationWire.encoder.encode(counted)).blockedCount, 2)
    }

    func testHubKeepsRuleAndGroupOnlyForBlockedEntries() async throws {
        let hub = DNSTelemetryHub(capacity: 10)
        let info = DNSProcessInfo(path: "/usr/bin/curl", userID: me)
        let blocked = DNSLogRecord(
            time: Date(), name: "t.example", queryType: "A", outcome: .blocked, route: "base", responseCode: 0, answerSummary: "A 0.0.0.0", message: "blocked",
            ruleID: "r1", groupID: "g1")
        let answered = DNSLogRecord(time: Date(), name: "ok.example", queryType: "A", outcome: .answered, ruleID: "smuggled", groupID: "smuggled")
        await hub.ingest([(blocked, info), (answered, info)])
        let result = try hub.query(DNSLogFilter(), limit: 10, viewer: me, includeOthers: false)
        XCTAssertEqual(result.entries.map(\.ruleID), ["r1", nil])
        XCTAssertEqual(result.entries.map(\.groupID), ["g1", nil])
        var filter = DNSLogFilter()
        filter.outcome = .blocked
        XCTAssertEqual(try hub.query(filter, limit: 10, viewer: me, includeOthers: false).entries.map(\.name), ["t.example"])
        filter = DNSLogFilter()
        filter.errorsOnly = true
        XCTAssertTrue(try hub.query(filter, limit: 10, viewer: me, includeOthers: false).entries.isEmpty, "a blocked query is not an error")
    }
}
