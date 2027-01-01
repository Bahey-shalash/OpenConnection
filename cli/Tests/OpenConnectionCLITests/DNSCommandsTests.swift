import AgentClient
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// `dns-log` against the fake service.
struct DNSCommandsTests {
    private func service() -> FakeService { FakeService(configuration: sampleConfiguration()) }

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

    @Test("log prints newest entries with the columns the dashboard has")
    func logPrintsNewestEntriesWithTheColumnsTheDashboardHas() async {
        let s = seeded()
        let run = await invoke(["dns-log"], service: s)
        #expect(run.status == 0, "\(run.err)")
        let lines = run.out.split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(
            lines[0].hasPrefix("2027-01-15 08:00:00  answered") && lines[0].contains("www.example.com") && lines[0].contains("-> 9.9.9.9:853 (tls)")
                && lines[0].contains("12 ms") && lines[0].contains("A 192.0.2.1") && lines[0].hasSuffix("[curl]"), "\(lines[0])")
        #expect(lines[1].contains("timeout") && lines[1].contains("5000 ms"), "\(lines[1])")
        #expect(lines[2].contains("(tls, exception)"), "\(lines[2])")
        #expect(lines[3].contains("(tls, secondary)"), "\(lines[3])")
        #expect(s.dnsFilters.first?.1 == 100)
        #expect(s.dnsFilters.first?.0.afterSequence == nil)
    }

    @Test("filters limit and JSON")
    func filtersLimitAndJSON() async throws {
        let s = seeded()
        let errors = await invoke(["dns-log", "-e", "--limit", "5"], service: s)
        #expect(errors.out.split(separator: "\n").count == 1)
        #expect(s.dnsFilters.last?.0.errorsOnly == true)
        #expect(s.dnsFilters.last?.1 == 5)
        let named = await invoke(
            ["dns-log", "--name", "corp", "--process", "curl", "--resolver", "exception", "--outcome", "answered", "--all-users", "--last", "5m"], service: s)
        #expect(named.status == 0)
        #expect(named.out.split(separator: "\n").count == 1)
        let f = try #require(s.dnsFilters.last?.0)
        #expect(f.nameContains == "corp")
        #expect(f.processContains == "curl")
        #expect(f.resolverContains == "exception")
        #expect(f.outcome == .answered)
        #expect(f.includeOtherUsers == true)
        #expect(f.since == Date(timeIntervalSince1970: 1_800_000_000 - 300))
        let json = await invoke(["dns-log", "-j", "--limit", "2"], service: s)
        let rows = try JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [[String: Any]]
        #expect(rows?.count == 2)
        #expect(rows?.last?["name"] as? String == "backup.example")
        for (args, text) in [
            (["dns-log", "--limit", "0"], "1 to 1000"), (["dns-log", "--limit", "1001"], "1 to 1000"), (["dns-log", "--outcome", "weird"], "--outcome must be"),
            (["dns-log", "--last", "x"], "cannot read time")
        ] {
            let run = await invoke(args, service: s)
            #expect(run.status == 2, "\(args)")
            #expect(run.err.contains(text), "\(run.err)")
        }
    }

    @Test("nothing to show explains on demand recording")
    func nothingToShowExplainsOnDemandRecording() async {
        let s = service()
        let run = await invoke(["dns-log"], service: s)
        #expect(run.status == 0)
        #expect(run.out == "")
        #expect(run.err.contains("only while somebody watches"))
    }

    @Test("stream follows from the last sequence and stops")
    func streamFollowsFromTheLastSequenceAndStops() async {
        let s = seeded()
        let sleeps = SleepLog()
        s.onDNSLog = { poll in
            if poll == 1 { s.dnsEntries.append(Wire.dnsEntry(5, "later.example", time: 1_800_000_040)) }
            if poll == 2 { s.dnsEntries.append(Wire.dnsEntry(6, "latest.example", outcome: "serverFailure", time: 1_800_000_050)) }
        }
        let run = await invoke(["dns-log", "-s", "--count", "3", "--interval", "0.5", "--limit", "10"], service: s, sleeps: sleeps)
        #expect(run.status == 0, "\(run.err)")
        let names = run.out.split(separator: "\n").map { $0.split(separator: " ").dropFirst(4).first.map(String.init) ?? "" }
        #expect(names.count == 6)
        #expect(run.out.contains("later.example") && run.out.contains("latest.example") && run.out.contains("serverFailure"))
        #expect(s.dnsFilters.map { $0.0.afterSequence } == [nil, 4, 5], "later polls ask only for entries after the last one the service handed out")
        #expect(sleeps.intervals == [0.5, 0.5])
        #expect(!run.err.contains("No entries"))
    }

    @Test("stream JSON is one object per line")
    func streamJSONIsOneObjectPerLine() async throws {
        let s = seeded()
        let run = await invoke(["dns-log", "-s", "-j", "--count", "1"], service: s)
        let lines = run.out.split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines { #expect(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] != nil) }
    }

    @Test("a server with a failed lookup does not read 100%, nor one with an answer 0%")
    func theEndsOfTheSuccessRateMeanWhatTheySay() {
        let rates = [(999, 1000), (1, 1000), (1000, 1000), (0, 5), (3, 4), (0, 0)].map { DNSCommands.successRate($0.0, of: $0.1) }
        #expect(rates == ["99%", "1%", "100%", "0%", "75%", "-"])
    }

    @Test("metrics view shows cards and staleness")
    func metricsViewShowsCardsAndStaleness() async {
        let s = service()
        let early = await invoke(["dns-log", "--metrics"], service: s)
        #expect(early.status == 1)
        #expect(early.err.contains("does not provide"))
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
            "baseRouteCount": 10, "queriesByProtocol": ["tls": 8, "udp": 2], "averageResponseTime": 0.04, "blockedCount": 1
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
        #expect(run.status == 0, "\(run.err)")
        for text in [
            "System summary (last 2 minutes)", "queries 12, answered 10, failed 1", "routes: base 10, profile 0, exception 2", "by protocol: tls 8, udp 2",
            "blocked by rules 1",

            "average response time 40 ms",
            "Primary resolver: 9.9.9.9:853 (tls)", "completed 10, succeeded 9 (90%), failed 1, aborted 1, secondary used 2", "average 31 ms, maximum 200 ms",
            "last failure: resolver timed out",
            "4 successes in a row", "HTTP version HTTP/2", "Exception resolver: 192.168.1.1:53 (udp)"
        ] { #expect(run.out.contains(text), "\(text)\n\(run.out)") }
        #expect(!run.out.contains("Secondary resolver"))
        #expect(!run.out.contains("stale"))
        let json = await invoke(["dns-log", "--metrics", "-j"], service: s)
        #expect(json.out.contains("\"summaryMetrics\""))
        s.dnsSnapshot = Wire.make(["receivedAt": "2027-01-15T07:00:00Z", "stale": true, "loggingActive": false] as [String: Any])
        let none = await invoke(["dns-log", "-m"], service: s)
        #expect(none.out.contains("No metrics yet"))
    }

    /// Pins invariants.md X47: `dns-log` reaches the service's `dnsLog` and `dns-log -m` its `dnsMetrics`. A service that lacks those
    /// calls (the protocol defaults) answers "not supported" with exit status 3. The `ClientService` forwarding itself is pinned against
    /// the real service in `RealServiceTests.testDNSAndGeoCallsReachTheRealServiceThroughClientService`.
    @Test("DNS commands reach the service calls and a minimal service answers not supported")
    func dNSCommandsReachTheServiceCallsAndAMinimalServiceAnswersNotSupported() async {
        let s = seeded()
        let log = await invoke(["dns-log"], service: s)
        #expect(log.status == 0, "\(log.err)")
        #expect(s.dnsFilters.count == 1, "dns-log reached the service's dnsLog once")
        struct Minimal: ServiceAPI {
            var principal: AgentPrincipal { AgentPrincipal(userID: 1, sessionID: "s") }
            func revisions() async throws -> ConfigurationRevisions { Wire.revisions(1, 1) }
            func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot { throw CLIError.failure("x") }
            func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { throw CLIError.failure("x") }
            func settings() async throws -> SettingsSnapshot { throw CLIError.failure("x") }
            func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { throw CLIError.failure("x") }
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
        #expect(run.status == 3)
        #expect(run.err.contains("not supported"))
        let metrics = await invoke(["dns-log", "-m"], service: Minimal())
        #expect(metrics.status == 3)
    }

    @Test("a name, an answer or a program's path cannot drive the terminal from the query log")
    func theQueryLogPrintsNoControlCharacters() async {
        let s = service()
        s.dnsEntries = [Wire.dnsEntry(1, "a\u{202E}b.example", process: "/tmp/x\u{85}y", answers: "A 1\u{9B}31m")]
        let out = await invoke(["dns-log"], service: s).out
        #expect(out.contains("a?b.example") && out.contains("[x?y]") && out.contains("A 1?31m"), "\(out.debugDescription)")
    }

    @Test("without a connected DNS proxy the empty log does not ask to try again")
    func anEmptyLogSaysThatTheProxyIsNotConnected() async {
        let s = FakeService(configuration: sampleConfiguration())
        s.verification.dnsProxyConnected = false
        for command in [["dns-log"], ["dns-log", "--stream", "--count", "2"]] {
            let run = await invoke(command, service: s)
            #expect(run.err.contains("The DNS proxy is not connected") && !run.err.contains("Run it again"), "\(command): \(run.err)")
        }
    }
}
