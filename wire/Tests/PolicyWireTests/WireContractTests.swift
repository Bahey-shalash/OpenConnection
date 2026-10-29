import XCTest
import Foundation
import PolicyCore
import PolicyWireTestSupport
import PolicyWire

/// The parts of the contract that are not one payload: request versions, the closed vocabularies, the typed failures and the
/// service names (CC-SVC-06, CC-SVC-07, CC-MDL-05, CC-ARCH-03).
final class WireContractTests: XCTestCase {
    private typealias F = WireGoldenFixtures

    /// Decodes `value`'s encoding once as it is and once with the `version` key removed, as a request written before the field existed.
    private func versions<T: Codable>(_ value: T, _ version: (T) -> Int, file: StaticString = #filePath, line: UInt = #line) throws -> (Int, Int) {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: WireCoding.encoder.encode(value)) as? [String: Any], file: file, line: line)
        let current = try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNotNil(object.removeValue(forKey: "version"), "\(T.self) carries a version", file: file, line: line)
        let old = try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        return (version(current), version(old))
    }

    /// Pins CC-SVC-06: every request family carries its version, and a request without the field decodes as the initial version.
    func testEveryRequestCarriesItsFamilyVersionAndDecodesWithoutIt() throws {
        let agent = WireVersion.agent
        let provider = WireVersion.provider
        let initial = WireVersion.initial
        XCTAssertEqual(initial, 1)
        let cases: [(String, (Int, Int), Int)] = [
            ("PromptReply", try versions(PromptReply(token: F.token, action: .deny), \.version), agent),
            ("ConfigurationChange", try versions(ConfigurationChange(expectedRevision: 1, operations: [.deleteRule(id: "r")]), \.version), agent),
            ("SettingsChange", try versions(SettingsChange(expectedRevision: 1, data: Data("{}".utf8)), \.version), agent),
            ("TrafficTopQuery", try versions(TrafficTopQuery(dimension: .process), \.version), agent),
            ("TrafficSeriesQuery", try versions(TrafficSeriesQuery(from: 0, to: 60, step: 60), \.version), agent),
            ("TrafficConnectionsQuery", try versions(TrafficConnectionsQuery(), \.version), agent),
            ("HideRequest", try versions(HideRequest(flowIDs: []), \.version), agent),
            ("RecryptRequest", try versions(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k"), \.version), agent),
            ("PromptCancelRequest", try versions(PromptCancelRequest(token: F.token), \.version), agent),
            ("SubscriptionDescriptor", try versions(F.descriptor, \.version), agent),
            ("SubscriptionRemoval", try versions(SubscriptionRemoval(id: "l"), \.version), agent),
            ("SubscriptionActivation", try versions(SubscriptionActivation(id: "l", active: true), \.version), agent),
            ("SubscriptionScheduleChange", try versions(SubscriptionScheduleChange(id: "l", updateIntervalSeconds: 0), \.version), agent),
            ("SubscriptionUpdateRequest", try versions(SubscriptionUpdateRequest(id: "l"), \.version), agent),
            ("ActiveProfileChange", try versions(ActiveProfileChange(profileID: nil), \.version), agent),
            ("IdentityChangeReply", try versions(IdentityChangeReply(token: F.token, action: .acceptModification), \.version), agent),
            ("CodeRequirementRemoval", try versions(CodeRequirementRemoval(key: "k"), \.version), agent),
            ("LogCategoryChange", try versions(LogCategoryChange(name: "*", level: .info), \.version), agent),
            ("DNSLogFilter", try versions(DNSLogFilter(), \.version), agent),
            ("DNSSubscription", try versions(DNSSubscription(), \.version), agent),
            ("TrafficGeoSummaryQuery", try versions(TrafficGeoSummaryQuery(), \.version), agent),
            (
                "ProviderFlowEnvelope",
                try versions(
                    ProviderFlowEnvelope(
                        id: F.flowUUID, sourceAppAuditToken: F.auditToken, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
                        observedAt: F.date), \.version), provider
            ),
            (
                "ProviderReport",
                try versions(
                    ProviderReport(flowID: F.flowUUID, disposition: .allow, observation: .init(sequence: 1, observedAt: F.date, sent: 0, received: 0)),
                    \.version), provider
            ),
            (
                "DNSObservationEnvelope",
                try versions(
                    DNSObservationEnvelope(
                        appAuditToken: F.auditToken, query: Data(), response: Data(), resolverHost: "h", resolverPort: 53, resolverTransport: .udp),
                    \.version), provider
            ),
            ("DNSMetricsReport", try versions(F.metricsReport, \.version), provider),
            ("DNSLogBatch", try versions(DNSLogBatch(entries: []), \.version), provider),
            ("DNSBlockRequest", try versions(DNSBlockRequest(queries: []), \.version), provider),
            ("ProcessLifecycleBatch", try versions(ProcessLifecycleBatch(events: []), \.version), WireVersion.lifecycle)
        ]
        for (name, decoded, expected) in cases {
            XCTAssertEqual(decoded.0, expected, name)
            XCTAssertEqual(decoded.1, initial, name)
        }
    }

    /// Asserts the wire text of every known value, and that a text this build does not know survives a round trip as `unknown`.
    private func assertVocabulary<V: WireVocabulary>(_ type: V.Type, _ texts: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(V.known.map(\.rawValue), texts, "\(V.self)", file: file, line: line)
        for value in V.known { XCTAssertEqual(try WireCoding.decoder.decode(V.self, from: WireCoding.encoder.encode(value)), value, file: file, line: line) }
        let future = try WireCoding.decoder.decode([V].self, from: Data(#"["from-a-newer-peer"]"#.utf8))
        XCTAssertEqual(future, [V.unknown("from-a-newer-peer")], file: file, line: line)
        XCTAssertEqual(String(decoding: try WireCoding.encoder.encode(future), as: UTF8.self), #"["from-a-newer-peer"]"#, file: file, line: line)
    }

    /// Pins CC-SVC-07: the vocabularies that used to be bare strings keep exactly the text they had.
    func testVocabulariesKeepTheirTextAndAcceptUnknownValues() throws {
        try assertVocabulary(TrafficOutcome.self, ["allowed", "denied", "unknown"])
        try assertVocabulary(TrafficStoreState.self, ["ok", "rollback-detected", "unavailable"])
        try assertVocabulary(SubscriptionUpdateOutcome.self, ["updated", "notModified", "failed", "skipped"])
        try assertVocabulary(NetworkInterfaceKind.self, ["wifi", "wired", "cellular", "loopback", "other"])
        try assertVocabulary(UnknownNetworkSetting.self, ["ask", "deactivate", "nothing", "activate"])
        try assertVocabulary(DNSResolverTransport.self, ["udp", "tcp", "tls", "https", "quic"])
        try assertVocabulary(DNSQueryChannel.self, ["udp", "tcp"])
        try assertVocabulary(DNSQueryRoute.self, ["exception", "profile", "base"])
        try assertVocabulary(FilterFailMode.self, ["allow", "denyOnOverload", "denyAll"])
        // A statistics row without a recorded verdict says "unknown"; it is a known value, not an unknown one.
        XCTAssertEqual(TrafficOutcome(rawValue: "unknown"), .unrecorded)
        XCTAssertEqual(ServiceSettings(json: Data(#"{"settings":{"profiles":{"unknownNetwork":"activate"}}}"#.utf8)).unknownNetwork, .activate)
        XCTAssertEqual(ServiceSettings(json: Data("{}".utf8)).unknownNetwork, .ask)
        // The fail mode (owner decision 1): an absent key, a value of another type and the app's own value.
        XCTAssertEqual(ServiceSettings(json: Data("{}".utf8)).filterFailMode, .allow)
        XCTAssertEqual(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":true}}}"#.utf8)).filterFailMode, .allow)
        XCTAssertEqual(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":"denyAll"}}}"#.utf8)).filterFailMode, .denyAll)
        XCTAssertEqual(ServiceSettings(json: Data(#"{"settings":{"general":{"filterFailMode":"later"}}}"#.utf8)).filterFailMode, .unknown("later"))
    }

    /// Pins CC-MDL-05: the refusals a client acts on are typed; their wire text is unchanged (`invalid:<code>`).
    func testServiceFailuresAreTypedAndKeepTheirCodes() {
        XCTAssertEqual(
            ServiceFailure.allCases.map(\.rawValue), ["process-running", "identity-change-pending", "statistics-rollback-detected", "statistics-unavailable"])
        for failure in ServiceFailure.allCases {
            let reply = ServiceReplyError.refused(failure)
            XCTAssertEqual(reply.wire, "invalid:" + failure.rawValue)
            XCTAssertEqual(ServiceReplyError(wire: reply.wire), reply)
            XCTAssertEqual(ServiceReplyError(wire: reply.wire).failure, failure)
        }
        XCTAssertNil(ServiceReplyError.invalid("Malformed request").failure)
        XCTAssertNil(ServiceReplyError.invalid("process-running, and more").failure, "a code is matched exactly, never as a substring")
        XCTAssertNil(ServiceReplyError.unauthorized.failure)
        XCTAssertEqual(ServiceFailure.allCases.filter(\.isStatistics), [.statisticsRollbackDetected, .statisticsUnavailable])
    }

    /// Pins CC-ARCH-03: the Swift declaration and `deployment/identities.json` name the same services and bundles.
    func testServiceNamesMatchTheIdentitiesFile() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("deployment/identities.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func value(_ path: String) -> String? {
            var node: Any? = json
            for key in path.split(separator: ".") { node = (node as? [String: Any])?[String(key)] }
            return node as? String
        }
        let expected: [(String, String)] = [
            ("namespace", ServiceNames.namespace), ("machServices.agent", ServiceNames.agentMachService),
            ("machServices.provider", ServiceNames.providerMachService), ("machServices.lifecycle", ServiceNames.lifecycleMachService),
            ("launchd.label", ServiceNames.launchdLabel), ("launchd.plist", ServiceNames.launchdPlistName),
            ("bundleIdentifiers.app", ServiceNames.appBundleIdentifier), ("bundleIdentifiers.filter", ServiceNames.filterBundleIdentifier),
            ("bundleIdentifiers.endpointSecurity", ServiceNames.endpointSecurityBundleIdentifier),
            ("bundleIdentifiers.daemon", ServiceNames.daemonBundleIdentifier), ("bundleIdentifiers.cli", ServiceNames.commandLineBundleIdentifier)
        ]
        for (path, swift) in expected { XCTAssertEqual(value(path), swift, path) }
        XCTAssertTrue((json["labels"] as? [String] ?? []).contains(ServiceNames.logSubsystem), "the log subsystem is a listed label")
        XCTAssertEqual(ServiceLog.subsystem, ServiceNames.logSubsystem)
    }
}
