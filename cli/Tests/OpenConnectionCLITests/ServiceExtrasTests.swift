import XCTest
import PolicyService
import AgentClient
import ConnectionHistory
@testable import OpenConnectionCLI
import PolicyWire

/// recrypt-config, debug-categories and dns-log against the fake service.
final class ServiceExtrasTests: XCTestCase {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

    // MARK: recrypt-config

    func testRecryptSendsTheCurrentRevisionAndTheNewKeyIdentifier() async {
        let s = service()
        let run = await invoke(["recrypt-config", "-p", "k2"], service: s)
        XCTAssertEqual(run.status, 0, run.err)
        XCTAssertEqual(s.calls, ["recrypt(7,k2)"])
        XCTAssertTrue(run.out.contains("key 'k2' (was 'k1')") && run.out.contains("configuration, settings") && run.out.contains("revision 8"), run.out)
        XCTAssertTrue(run.err.contains("previous key can be removed"))
        let json = await invoke(["recrypt-config", "-j", "--password", "k3", "--expect-revision", "8"], service: s)
        XCTAssertEqual(json.status, 0, json.err)
        XCTAssertTrue(json.out.contains("\"previousKeyIdentifier\" : \"k2\""), json.out)
        XCTAssertEqual(s.calls.last, "recrypt(8,k3)")
    }
    func testRecryptDryRunChangesNothingAndTheCurrentKeyOptionIsIgnoredWithANote() async {
        let s = service()
        let dry = await invoke(["recrypt-config", "-n", "-p", "k2"], service: s)
        XCTAssertEqual(dry.status, 0)
        XCTAssertTrue(dry.out.contains("Would re-encrypt") && dry.out.contains("revision 7") && dry.out.contains("'k2'"))
        XCTAssertEqual(s.calls, [])
        let ignored = await invoke(["recrypt-config", "-c", "old", "-p", "k2"], service: s)
        XCTAssertEqual(ignored.status, 0)
        XCTAssertTrue(ignored.err.contains("-c is ignored"))
    }
    func testRecryptRefusalsAndServiceErrors() async {
        let s = service()
        for (args, text) in [
            (["recrypt-config"], "-p <new key identifier>"), (["recrypt-config", "-p", "k2", "/some/file"], "unexpected argument /some/file"),
            (["recrypt-config", "-p", ""], "1 to 128"),
            (["recrypt-config", "-p", "bad\u{1}key"], "printable"), (["recrypt-config", "-p", String(repeating: "k", count: 129)], "1 to 128"),
            (["recrypt-config", "-p", "k2", "--expect-revision", "x"], "needs a number")
        ] {
            let run = await invoke(args, service: s)
            XCTAssertEqual(run.status, 2, "\(args)")
            XCTAssertTrue(run.err.contains(text), run.err)
        }
        XCTAssertEqual(s.calls, [], "nothing reached the service")
        let same = await invoke(["recrypt-config", "-p", "k1"], service: s)
        XCTAssertEqual(same.status, 1)
        XCTAssertTrue(same.err.contains("different, valid key identifier"), same.err)
        let stale = await invoke(["recrypt-config", "-p", "k2", "--expect-revision", "3"], service: s)
        XCTAssertEqual(stale.status, 1)
        XCTAssertTrue(stale.err.contains("revision 7"), stale.err)
        s.failRecryptWith = .unauthorized
        let denied = await invoke(["recrypt-config", "-p", "k2"], service: s)
        XCTAssertEqual(denied.status, 1)
        XCTAssertTrue(denied.err.contains("not authorised"))
        s.failRecryptWith = .invalid("Unknown or unusable key")
        let missing = await invoke(["recrypt-config", "-p", "nokey"], service: s)
        XCTAssertEqual(missing.status, 1)
        XCTAssertTrue(missing.err.contains("Unknown or unusable key"))
    }

    // MARK: debug-categories

    func testListingShowsLevelsAndFiltersByName() async {
        let s = service()
        let all = await invoke(["debug-categories"], service: s)
        XCTAssertEqual(all.status, 0)
        XCTAssertTrue(all.out.contains("CATEGORY") && all.out.contains("LEVEL") && all.out.contains("subscriptions") && all.out.contains("notice"), all.out)
        XCTAssertEqual(all.out.split(separator: "\n").count, 9)
        let named = await invoke(["debug-categories", "dns", "ipc"], service: s)
        XCTAssertEqual(named.out.split(separator: "\n").count, 3)
        let bad = await invoke(["debug-categories", "nonsense"], service: s)
        XCTAssertEqual(bad.status, 2)
        XCTAssertTrue(bad.err.contains("unknown category 'nonsense'") && bad.err.contains("known:"))
        XCTAssertEqual(s.calls.filter { $0.hasPrefix("setLogCategory") }, [])
        let json = await invoke(["debug-categories", "-j", "dns"], service: s)
        XCTAssertTrue(json.out.contains("\"name\" : \"dns\""), json.out)
    }
    func testAddDeleteSetAndFactoryReset() async {
        let s = service()
        let add = await invoke(["debug-categories", "-a", "policy", "dns"], service: s)
        XCTAssertEqual(add.status, 0, add.err)
        XCTAssertEqual(s.logLevels["policy"], .debug)
        XCTAssertEqual(s.logLevels["dns"], .debug)
        XCTAssertEqual(s.logLevels["ipc"], .notice)
        XCTAssertTrue(add.out.contains("debug"), "the whole new state is printed")
        let level = await invoke(["debug-categories", "-a", "ipc", "--level", "info"], service: s)
        XCTAssertEqual(level.status, 0)
        XCTAssertEqual(s.logLevels["ipc"], .info)
        let del = await invoke(["debug-categories", "-d", "policy"], service: s)
        XCTAssertEqual(del.status, 0)
        XCTAssertEqual(s.logLevels["policy"], .notice)
        XCTAssertEqual(s.logLevels["dns"], .debug)
        let set = await invoke(["debug-categories", "-s", "filter"], service: s)
        XCTAssertEqual(set.status, 0)
        XCTAssertEqual(s.logLevels["filter"], .debug)
        XCTAssertEqual(s.logLevels.filter { $0.value != .notice }.map(\.key), ["filter"], "everything else went back to the default")
        let reset = await invoke(["debug-categories", "-f"], service: s)
        XCTAssertEqual(reset.status, 0)
        XCTAssertTrue(s.logLevels.values.allSatisfy { $0 == .notice })
        XCTAssertTrue(s.calls.contains("setLogCategory(*,notice)"))
        let clearAll = await invoke(["debug-categories", "-s"], service: s)
        XCTAssertEqual(clearAll.status, 0, "-s with no names resets everything")
    }
    func testDebugCategoriesRejectsBadUse() async {
        let s = service()
        for (args, text) in [
            (["debug-categories", "-a"], "at least one category"), (["debug-categories", "-d"], "at least one category"),
            (["debug-categories", "-a", "-d", "dns"], "only one of"),
            (["debug-categories", "-f", "dns"], "takes no category names"), (["debug-categories", "-a", "dns", "--level", "loud"], "--level must be"),
            (["debug-categories", "-a", "nonsense"], "unknown category")
        ] {
            let run = await invoke(args, service: s)
            XCTAssertEqual(run.status, 2, "\(args)")
            XCTAssertTrue(run.err.contains(text), "\(args): \(run.err)")
        }
        XCTAssertEqual(s.calls.filter { $0.hasPrefix("setLogCategory") }, [])
        s.logLevels = [:]
    }

    // MARK: dns-log

    private func seeded() -> FakeService {
        let s = service()
        s.dnsEntries = [
            Wire.dnsEntry(1, "www.example.com", time: 1_800_000_000),
            Wire.dnsEntry(2, "slow.example", outcome: "timeout", time: 1_800_000_010, answers: nil, latency: 5000),
            Wire.dnsEntry(3, "corp.example", time: 1_800_000_020, resolver: "192.168.1.1:53", role: "exception"),
            Wire.dnsEntry(4, "backup.example", time: 1_800_000_030, secondary: true)
        ]
        return s
    }
    func testLogPrintsNewestEntriesWithTheColumnsTheDashboardHas() async {
        let s = seeded()
        let run = await invoke(["dns-log"], service: s)
        XCTAssertEqual(run.status, 0, run.err)
        let lines = run.out.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(
            lines[0].hasPrefix("2027-01-15 08:00:00  answered") && lines[0].contains("www.example.com") && lines[0].contains("-> 9.9.9.9:853 (tls)")
                && lines[0].contains("12 ms") && lines[0].contains("A 192.0.2.1") && lines[0].hasSuffix("[curl]"), lines[0])
        XCTAssertTrue(lines[1].contains("timeout") && lines[1].contains("5000 ms"), lines[1])
        XCTAssertTrue(lines[2].contains("(tls, exception)"), lines[2])
        XCTAssertTrue(lines[3].contains("(tls, secondary)"), lines[3])
        XCTAssertEqual(s.dnsFilters.first?.1, 100)
        XCTAssertNil(s.dnsFilters.first?.0.afterSequence)
    }
    func testFiltersLimitAndJSON() async throws {
        let s = seeded()
        let errors = await invoke(["dns-log", "-e", "--limit", "5"], service: s)
        XCTAssertEqual(errors.out.split(separator: "\n").count, 1)
        XCTAssertEqual(s.dnsFilters.last?.0.errorsOnly, true)
        XCTAssertEqual(s.dnsFilters.last?.1, 5)
        let named = await invoke(
            ["dns-log", "--name", "corp", "--process", "curl", "--resolver", "exception", "--outcome", "answered", "--all-users", "--last", "5m"], service: s)
        XCTAssertEqual(named.status, 0)
        XCTAssertEqual(named.out.split(separator: "\n").count, 1)
        let f = try XCTUnwrap(s.dnsFilters.last?.0)
        XCTAssertEqual(f.nameContains, "corp")
        XCTAssertEqual(f.processContains, "curl")
        XCTAssertEqual(f.resolverContains, "exception")
        XCTAssertEqual(f.outcome, .answered)
        XCTAssertEqual(f.includeOtherUsers, true)
        XCTAssertEqual(f.since, Date(timeIntervalSince1970: 1_800_000_000 - 300))
        let json = await invoke(["dns-log", "-j", "--limit", "2"], service: s)
        let rows = try JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [[String: Any]]
        XCTAssertEqual(rows?.count, 2)
        XCTAssertEqual(rows?.last?["name"] as? String, "backup.example")
        for (args, text) in [
            (["dns-log", "--limit", "0"], "1 to 1000"), (["dns-log", "--limit", "1001"], "1 to 1000"), (["dns-log", "--outcome", "weird"], "--outcome must be"),
            (["dns-log", "--last", "x"], "cannot read time")
        ] {
            let run = await invoke(args, service: s)
            XCTAssertEqual(run.status, 2, "\(args)")
            XCTAssertTrue(run.err.contains(text), run.err)
        }
    }
    func testNothingToShowExplainsOnDemandRecording() async {
        let s = service()
        let run = await invoke(["dns-log"], service: s)
        XCTAssertEqual(run.status, 0)
        XCTAssertEqual(run.out, "")
        XCTAssertTrue(run.err.contains("only while somebody watches"))
    }
    func testStreamFollowsFromTheLastSequenceAndStops() async {
        let s = seeded()
        let sleeps = SleepLog()
        s.onDNSLog = { poll in
            if poll == 1 { s.dnsEntries.append(Wire.dnsEntry(5, "later.example", time: 1_800_000_040)) }
            if poll == 2 { s.dnsEntries.append(Wire.dnsEntry(6, "latest.example", outcome: "serverFailure", time: 1_800_000_050)) }
        }
        let run = await invoke(["dns-log", "-s", "--count", "3", "--interval", "0.5", "--limit", "10"], service: s, sleeps: sleeps)
        XCTAssertEqual(run.status, 0, run.err)
        let names = run.out.split(separator: "\n").map { $0.split(separator: " ").dropFirst(4).first.map(String.init) ?? "" }
        XCTAssertEqual(names.count, 6)
        XCTAssertTrue(run.out.contains("later.example") && run.out.contains("latest.example") && run.out.contains("serverFailure"))
        XCTAssertEqual(s.dnsFilters.map { $0.0.afterSequence }, [nil, 4, 5], "later polls ask only for entries after the last one the service handed out")
        XCTAssertEqual(sleeps.intervals, [0.5, 0.5])
        XCTAssertFalse(run.err.contains("No entries"))
    }
    func testStreamJSONIsOneObjectPerLine() async throws {
        let s = seeded()
        let run = await invoke(["dns-log", "-s", "-j", "--count", "1"], service: s)
        let lines = run.out.split(separator: "\n")
        XCTAssertEqual(lines.count, 4)
        for line in lines { XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]) }
    }

    func testMetricsViewShowsCardsAndStaleness() async {
        let s = service()
        let early = await invoke(["dns-log", "--metrics"], service: s)
        XCTAssertEqual(early.status, 1)
        XCTAssertTrue(early.err.contains("does not provide"))
        let card: [String: Any] = [
            "creationDate": "2027-01-15T07:00:00Z", "endpoint": "9.9.9.9:853", "dnsProtocol": "tls", "completionCount": 10, "successCount": 9,
            "failureCount": 1, "secondaryUsageCount": 2,
            "lastCompletionDate": "2027-01-15T07:59:00Z", "lastError": "resolver timed out", "lastErrorDate": "2027-01-15T07:58:00Z",
            "consecutiveOutcomeCount": 4, "lastOutcomeSucceeded": true,
            "averageResponseTime": 0.031, "maximumResponseTime": 0.2, "runningCount": 0, "abortionCount": 1, "transportMetrics": ["httpVersion": "HTTP/2"]
        ]
        let summary: [String: Any] = [
            "creationDate": "2027-01-15T07:00:00Z", "windowSeconds": 120, "queryCount": 12, "answeredCount": 10, "failureCount": 1, "formatErrorCount": 0,
            "refusedCount": 0, "notImplementedCount": 0,
            "droppedCount": 0, "truncatedCount": 1, "abortionCount": 1, "runningCount": 0, "exceptionRouteCount": 2, "profileRouteCount": 0,
            "baseRouteCount": 10, "queriesByProtocol": ["tls": 8, "udp": 2], "averageResponseTime": 0.04
        ]
        s.dnsSnapshot = Wire.make(
            [
                "report": [
                    "summaryMetrics": summary, "primaryResolverMetrics": card,
                    "exceptionResolverMetrics": card.merging(["endpoint": "192.168.1.1:53", "dnsProtocol": "udp"]) { $1 }
                ],
                "receivedAt": "2027-01-15T07:59:58Z", "stale": false, "loggingActive": false
            ] as [String: Any])
        let run = await invoke(["dns-log", "-m"], service: s)
        XCTAssertEqual(run.status, 0, run.err)
        for text in [
            "System summary (last 2 minutes)", "queries 12, answered 10, failed 1", "routes: base 10, profile 0, exception 2", "by protocol: tls 8, udp 2",
            "average response time 40 ms",
            "Primary resolver: 9.9.9.9:853 (tls)", "completed 10, succeeded 9 (90%), failed 1, aborted 1, secondary used 2", "average 31 ms, maximum 200 ms",
            "last failure: resolver timed out",
            "4 successes in a row", "HTTP version HTTP/2", "Exception resolver: 192.168.1.1:53 (udp)"
        ] { XCTAssertTrue(run.out.contains(text), "\(text)\n\(run.out)") }
        XCTAssertFalse(run.out.contains("Secondary resolver"))
        XCTAssertFalse(run.out.contains("stale"))
        let json = await invoke(["dns-log", "--metrics", "-j"], service: s)
        XCTAssertTrue(json.out.contains("\"summaryMetrics\""))
        s.dnsSnapshot = Wire.make(["receivedAt": "2027-01-15T07:00:00Z", "stale": true, "loggingActive": false] as [String: Any])
        let none = await invoke(["dns-log", "-m"], service: s)
        XCTAssertTrue(none.out.contains("No metrics yet"))
    }

    /// Pins invariants.md X47: `dns-log` reaches the service's `dnsLog` and `dns-log -m` its `dnsMetrics`. A service that lacks those
    /// calls (the protocol defaults) answers "not supported" with exit status 3. The `ClientService` forwarding itself is pinned against
    /// the real service in `RealServiceTests.testDNSAndGeoCallsReachTheRealServiceThroughClientService`.
    func testDNSCommandsReachTheServiceCallsAndAMinimalServiceAnswersNotSupported() async {
        let s = seeded()
        let log = await invoke(["dns-log"], service: s)
        XCTAssertEqual(log.status, 0, log.err)
        XCTAssertEqual(s.dnsFilters.count, 1, "dns-log reached the service's dnsLog once")
        struct Minimal: ServiceAPI {
            var principal: AgentPrincipal { AgentPrincipal(userID: 1, sessionID: "s") }
            func revisions() async throws -> ConfigurationRevisions { Wire.revisions(1, 1) }
            func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot { throw CLIError.failure("x") }
            func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { throw CLIError.failure("x") }
            func settings() async throws -> SettingsSnapshot { throw CLIError.failure("x") }
            func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { throw CLIError.failure("x") }
            func history() async throws -> UserHistorySnapshot { throw CLIError.failure("x") }
            func trafficConnections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { [] }
            func trafficTop(_ query: TrafficTopQuery) async throws -> [TrafficRank] { [] }
            func trafficOverview() async throws -> TrafficOverview { throw CLIError.failure("x") }
            func activeProfile() async throws -> ActiveProfileState { throw CLIError.failure("x") }
            func setActiveProfile(_ id: String?) async throws -> ActiveProfileState { throw CLIError.failure("x") }
            func subscriptions() async throws -> [SubscriptionInfo] { [] }
            func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult { throw CLIError.failure("x") }
            func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult { throw CLIError.failure("x") }
            func logCategories() async throws -> [LogCategoryInfo] { [] }
            func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] { [] }
        }
        let run = await invoke(["dns-log"], service: Minimal())
        XCTAssertEqual(run.status, 3)
        XCTAssertTrue(run.err.contains("not supported"))
        let metrics = await invoke(["dns-log", "-m"], service: Minimal())
        XCTAssertEqual(metrics.status, 3)
    }
}
