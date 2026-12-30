import Testing
import Foundation
import PolicyCore
import PolicyWireTestSupport
import SharedTestSupport
import PolicyWire

/// Golden payloads of the agent RPCs added from 27 October 2026, in `WireCoding` (sorted keys, ISO 8601 dates). The subscription,
/// cancel and filter-verification payloads of `ManagementWire.swift` are in `ManagementWireGoldenTests`.
struct ConfigurationWireGoldenTests {
    private typealias F = WireGoldenFixtures
    private let topic = "ConfigurationWire"

    @discardableResult
    private func expectGolden<T: Codable>(_ value: T, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> String
    {
        try GoldenFile.expectCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md X10 and D52: the coders sort keys and write ISO 8601 dates, never reference-date seconds.
    @Test("coders sort keys and write ISO 8601 dates")
    func codersSortKeysAndWriteISO8601Dates() throws {
        let text = String(decoding: try WireCoding.encoder.encode(["b": F.date, "a": F.later]), as: UTF8.self)
        #expect(text == #"{"a":"2027-01-15T08:01:00Z","b":"2027-01-15T08:00:00Z"}"#)
        #expect(ConfigurationWire.maximumRequestBytes == 8 * 1024 * 1024)
        #expect(ConfigurationWire.maximumSettingsBytes == 256 * 1024)
        #expect(ConfigurationWire.maximumOperations == 10_000)
        // A plain decoder cannot read the ISO text, and the wire decoder cannot read reference-date seconds: mixing them fails or shifts.
        #expect(throws: (any Error).self) { try JSONDecoder().decode([String: Date].self, from: Data(text.utf8)) }
        #expect(throws: (any Error).self) { try WireCoding.decoder.decode([String: Date].self, from: Data(#"{"a":821692800}"#.utf8)) }
    }

    /// Pins invariants.md X17 (prompt reply and its result).
    @Test("the prompt reply and its result match their goldens")
    func promptReplyAndResult() throws {
        var rule = F.rule
        rule.groupID = nil
        let text = try expectGolden(PromptReply(token: F.token, action: .deny, rule: rule, rememberIdentity: false), "PromptReply")
        #expect(text.contains(#""token":"00000000-0000-4000-8000-000000000001""#))
        try expectGolden(
            PromptReplyResult(
                decision: F.decision, ruleStored: true, ruleID: "rule-1", revision: 4, ruleError: nil, codeRequirementsStored: ["/usr/bin/curl"]),
            "PromptReplyResult")
    }

    /// Pins invariants.md X17 (revisions, snapshot, change and change result) and the synthesized form of every operation.
    @Test("the configuration payloads and every operation match their goldens")
    func configurationPayloadsAndEveryOperation() throws {
        try expectGolden(ConfigurationRevisions(revision: 3, settingsRevision: 2), "ConfigurationRevisions")
        try expectGolden(
            ConfigurationRevisions(revision: 3, settingsRevision: 2, repairs: StorageRepairs(rules: true, settings: false, emptiedLists: ["ads"])),
            "ConfigurationRevisions-repairs")
        try expectGolden(
            ConfigurationRevisions(
                revision: 3, settingsRevision: 2,
                repairs: StorageRepairs(rules: true, settings: false, emptiedLists: [], afterCrashes: true, pausedLists: ["ads"], serviceFile: true)),
            "ConfigurationRevisions-crashes")
        let snapshot = ConfigurationSnapshot(
            revision: 3, settingsRevision: 2, configuration: F.configuration, activeProfileID: "work", effectiveMode: .interactive,
            omittedRuleCounts: ["group-1": 1])
        let snapshotText = try expectGolden(snapshot, "ConfigurationSnapshot")
        #expect(snapshotText.contains(#""deadline":"2027-01-15T08:00:00Z""#), "rule dates travel as ISO 8601")
        let operations: [ConfigurationOperation] = [
            .upsertRule(F.rule), .deleteRule(id: "rule-1"), .setRuleEnabled(id: "rule-1", enabled: false), .upsertGroup(RuleGroup(id: "group-2")),
            .deleteGroup(id: "group-2", deleteRules: true), .upsertProfile(Profile(id: "home", name: "Home")), .deleteProfile(id: "home"),
            .setOperationMode(.silentAllow), .setActiveProfile("work"), .setActiveProfile(nil), .replaceConfiguration(F.configuration),
            .replaceNameList(group: RuleGroup(id: "list", isBlocklist: true), names: ["a.example"])
        ]
        let change = try expectGolden(ConfigurationChange(expectedRevision: 3, operations: operations), "ConfigurationChange")
        // Case name as key, labelled payload; an unlabelled value is `_0`.
        for fragment in [
            #"{"deleteRule":{"id":"rule-1"}}"#, #"{"setRuleEnabled":{"enabled":false,"id":"rule-1"}}"#,
            #"{"deleteGroup":{"deleteRules":true,"id":"group-2"}}"#, #"{"setOperationMode":{"_0":"silentAllow"}}"#,
            #"{"setActiveProfile":{"_0":"work"}}"#, #"{"setActiveProfile":{}}"#
        ] {
            #expect(change.contains(fragment), "\(fragment)")
        }
        try expectGolden(
            ConfigurationChangeResult(revision: 4, activeProfileID: "work", effectiveMode: .interactive, removedRuleIDs: ["rule-0"]),
            "ConfigurationChangeResult")
    }

    /// Pins invariants.md X17 (settings snapshot and change: `data` is base64 of the JSON object).
    @Test("the settings payloads match their goldens")
    func settingsPayloads() throws {
        let object = Data(#"{"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)
        let snapshot = try expectGolden(SettingsSnapshot(revision: 2, data: object), "SettingsSnapshot")
        #expect(snapshot.contains(#""data":"\#(object.base64EncodedString())""#))
        #expect(try WireCoding.decoder.decode(SettingsSnapshot.self, from: Data(snapshot.utf8)).callerIsWriter == nil, "an older service's reply")
        try expectGolden(SettingsSnapshot(revision: 2, data: object, callerIsWriter: false), "SettingsSnapshotWithWriterStanding")
        try expectGolden(SettingsChange(expectedRevision: 2, data: object), "SettingsChange")
    }

    /// Pins invariants.md X10 (monitor queries and replies; times in them are Unix seconds, not dates).
    @Test("the traffic payloads match their goldens")
    func trafficPayloads() throws {
        try expectGolden(TrafficTopQuery(dimension: .process, windowSeconds: 3600, metric: .bytesIn, limit: 5), "TrafficTopQuery")
        try expectGolden([TrafficRank(name: "/usr/bin/curl", totals: F.totals)], "TrafficRankList")
        try expectGolden(TrafficSeriesQuery(dimension: .host, name: "example.com", from: 1_800_000_000, to: 1_800_003_600, step: 60), "TrafficSeriesQuery")
        try expectGolden([TrafficSeriesPoint(start: 1_800_000_000, totals: F.totals)], "TrafficSeriesPointList")
        var query = TrafficConnectionsQuery(sort: .totalBytesDescending, limit: 50, offset: 10)
        query.process = "/usr/bin/curl"
        query.outcome = .denied
        query.seenSince = 1_800_000_000
        query.includeOtherUsers = true
        try expectGolden(query, "TrafficConnectionsQuery")
        let row = TrafficConnectionRow(
            connectionID: F.flowUUID.uuidString, process: "/Applications/Example.app", host: "example.com", domain: "example.com",
            remoteAddress: "203.0.113.9", remotePort: 443, ruleID: "rule-1", outcome: .allowed, firstSeen: 1_800_000_000, lastSeen: 1_800_000_060,
            closedAt: nil, bytesIn: 100, bytesOut: 200, userID: 501, location: F.location, via: "/usr/bin/curl", direction: .outgoing,
            transport: .tcp)
        try expectGolden([row], "TrafficConnectionRowList")
        try expectGolden(TrafficOverview(all: F.totals, hidden: F.totals, activeConnections: 1, watermark: 1_800_000_000), "TrafficOverview")
        try expectGolden([RuleUsageEntry(ruleID: "rule-1", lastMatch: 1_800_000_000, matchCount: 9)], "RuleUsageEntryList")
        try expectGolden(HideRequest(flowIDs: [F.flowUUID.uuidString]), "HideRequest")
        try expectGolden(HideResult(hiddenInTraffic: 1, hiddenInHistory: 1), "HideResult")
        try expectGolden(
            TrafficStoreStatus(state: .rollbackDetected, generation: 4, recordedGeneration: 5, foundGeneration: 4, droppedJobs: 0), "TrafficStoreStatus")
        var geo = TrafficGeoSummaryQuery(windowSeconds: 86_400, groupBy: .country, limit: 100)
        geo.outcome = .allowed
        try expectGolden(geo, "TrafficGeoSummaryQuery")
        let group = TrafficGeoGroup(
            key: "CH|Zurich|Zurich", location: F.location, connections: 2, activeConnections: 1, allowed: 2, denied: 0, bytesIn: 10, bytesOut: 20,
            lastSeen: 1_800_000_000)
        try expectGolden(
            TrafficGeoSummary(
                windowSeconds: 86_400, groupBy: .location, groups: [group], totalConnections: 2, truncated: false, databaseAvailable: true,
                attribution: "Example GeoIP", attributionURL: "https://geo.example"),
            "TrafficGeoSummary")
    }

    /// Pins invariants.md X10 (re-encryption request and result).
    @Test("the re-encryption payloads match their goldens")
    func recryptPayloads() throws {
        try expectGolden(RecryptRequest(expectedRevision: 3, newKeyIdentifier: "configuration-v2"), "RecryptRequest")
        try expectGolden(
            RecryptResult(
                keyIdentifier: "configuration-v2", previousKeyIdentifier: "configuration-v1", revision: 4, settingsRevision: 3,
                rewritten: ["configuration", "settings", "state", "codeRequirements"]),
            "RecryptResult")
    }

    /// Pins invariants.md X10 (active profile and network payloads, ISO 8601 dates).
    @Test("the active profile and network payloads match their goldens")
    func profileAndNetworkPayloads() throws {
        let state = try expectGolden(ActiveProfileState(profileID: "work", source: .automatic, changedAt: F.date, persisted: true), "ActiveProfileState")
        #expect(state.contains(#""changedAt":"\#(F.isoDate)""#))
        try expectGolden(ActiveProfileChange(profileID: "work"), "ActiveProfileChange")
        try expectGolden(F.networkStatus, "NetworkStatus")
        try expectGolden(F.fullNetworkStatus, "NetworkStatusInFull")
    }

    /// Pins invariants.md X28 and X29 (the change notification a subscriber receives).
    @Test("the change notification matches its golden")
    func changeNotification() throws {
        let notification = ChangeNotification(
            sequence: 3, kinds: [.configuration, .prompts],
            state: ChangeState(
                revisions: ConfigurationRevisions(revision: 3, settingsRevision: 2), activeProfileID: "work", pendingPromptCount: 1, filterMismatchCount: 0))
        try expectGolden(notification, "ChangeNotification")
        #expect(
            ChangeKind.allCases.map(\.rawValue) == ["configuration", "settings", "activeProfile", "subscriptions", "prompts", "network", "filterVerification"])
    }

    /// Pins invariants.md X10 and CC-SVC-06: the application change payloads. A `Prompt` inside them is ISO 8601, like `prompts`.
    @Test("the application change payloads match their goldens")
    func applicationChangePayloads() throws {
        try expectGolden([F.codeRequirement], "CodeRequirementRecordList")
        try expectGolden(IdentityChangeReply(token: F.token, action: .acceptModification), "IdentityChangeReply")
        let result = IdentityChangeResult(
            action: .disableIdentityCheck, decision: nil, prompt: F.prompt, records: [], removedKeys: [F.codeRequirement.key], ruleID: nil, ruleError: nil)
        let text = try expectGolden(result, "IdentityChangeResult")
        #expect(text.contains(#""timestamp":"\#(F.isoDate)""#), "the same Prompt type, ISO 8601 on every route")
        try expectGolden(CodeRequirementRemoval(key: F.codeRequirement.key), "CodeRequirementRemoval")
    }

    /// Pins invariants.md X10 (log category payloads).
    @Test("the log category payloads match their goldens")
    func logPayloads() throws {
        try expectGolden([LogCategoryInfo(name: "policy", level: .notice, subsystem: "local.openconnection.daemon")], "LogCategoryInfoList")
        try expectGolden(LogCategoryChange(name: "*", level: .debug), "LogCategoryChange")
        #expect(LogCategory.allCases.map(\.rawValue) == ["policy", "prompts", "dns", "filter", "subscriptions", "statistics", "config", "ipc"])
        #expect(LogLevel.allCases.map(\.rawValue) == ["off", "error", "notice", "info", "debug"])
    }

    /// Pins invariants.md X10 and X42 (DNS dashboard, log and push payloads sent to agents).
    @Test("the DNS payloads sent to agents match their goldens")
    func dnsAgentPayloads() throws {
        try expectGolden(F.metricsSnapshot, "DNSMetricsSnapshot")
        var filter = DNSLogFilter()
        filter.afterSequence = 6
        filter.since = F.date
        filter.outcome = .blocked
        filter.includeOtherUsers = false
        try expectGolden(filter, "DNSLogFilter")
        try expectGolden(DNSLogResult(entries: [F.logEntry], lastSequence: 7, missed: 0, loggingActive: true, capacity: 2000), "DNSLogResult")
        try expectGolden(DNSSubscription(metrics: true, log: false, includeOtherUsers: nil), "DNSSubscription")
        try expectGolden(DNSSubscriptionReply(metrics: F.metricsSnapshot, lastLogSequence: 7, capacity: 2000), "DNSSubscriptionReply")
        try expectGolden(DNSPush(sequence: 2, metrics: nil, entries: [F.logEntry], previousLogSequence: 6, lastLogSequence: 7), "DNSPush")
    }
}
