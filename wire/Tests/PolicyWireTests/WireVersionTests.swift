import Foundation
import PolicyCore
import PolicyWire
import PolicyWireTestSupport
import Testing

/// The version every request family carries (CC-SVC-06, CC-ARCH-03).
struct WireVersionTests {
    private typealias F = WireGoldenFixtures

    /// One request type: its name, how to decode it with and without its `version` key, and the family version it carries now.
    struct Request: Sendable, CustomTestStringConvertible {
        let name: String
        let expected: Int
        let decode: @Sendable () throws -> (current: Int, old: Int)
        var testDescription: String { name }

        init<T: Codable>(_ value: @autoclosure @escaping @Sendable () -> T, version: @escaping @Sendable (T) -> Int, carries expected: Int) {
            name = "\(T.self)"
            self.expected = expected
            decode = { try WireVersionTests.versions(value(), version) }
        }
    }

    /// Decodes `value`'s encoding once as it is and once with the `version` key removed, as a request written before the field existed.
    private static func versions<T: Codable>(
        _ value: T, _ version: (T) -> Int, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> (current: Int, old: Int) {
        var object = try #require(try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(value)) as? [String: Any], sourceLocation: sourceLocation)
        let current = try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(object.removeValue(forKey: "version") != nil, "\(T.self) carries a version", sourceLocation: sourceLocation)
        let old = try WireCoding.decoder.decode(T.self, from: JSONSerialization.data(withJSONObject: object))
        return (version(current), version(old))
    }

    private static let agent = WireVersion.agent
    private static let provider = WireVersion.provider

    static let requests: [Request] = [
        Request(PromptReply(token: F.token, action: .deny), version: \.version, carries: agent),
        Request(ConfigurationChange(expectedRevision: 1, operations: [.deleteRule(id: "r")]), version: \.version, carries: agent),
        Request(SettingsChange(expectedRevision: 1, data: Data("{}".utf8)), version: \.version, carries: agent),
        Request(TrafficTopQuery(dimension: .process), version: \.version, carries: agent),
        Request(TrafficSeriesQuery(from: 0, to: 60, step: 60), version: \.version, carries: agent),
        Request(TrafficConnectionsQuery(), version: \.version, carries: agent),
        Request(HideRequest(flowIDs: []), version: \.version, carries: agent),
        Request(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k"), version: \.version, carries: agent),
        Request(PromptCancelRequest(token: F.token), version: \.version, carries: agent),
        Request(F.descriptor, version: \.version, carries: agent),
        Request(SubscriptionRemoval(id: "l"), version: \.version, carries: agent),
        Request(SubscriptionActivation(id: "l", active: true), version: \.version, carries: agent),
        Request(SubscriptionScheduleChange(id: "l", updateIntervalSeconds: 0), version: \.version, carries: agent),
        Request(SubscriptionUpdateRequest(id: "l"), version: \.version, carries: agent),
        Request(ActiveProfileChange(profileID: nil), version: \.version, carries: agent),
        Request(IdentityChangeReply(token: F.token, action: .acceptModification), version: \.version, carries: agent),
        Request(CodeRequirementRemoval(key: "k"), version: \.version, carries: agent),
        Request(LogCategoryChange(name: "*", level: .info), version: \.version, carries: agent),
        Request(DNSLogFilter(), version: \.version, carries: agent),
        Request(DNSSubscription(), version: \.version, carries: agent),
        Request(TrafficGeoSummaryQuery(), version: \.version, carries: agent),
        Request(
            ProviderFlowEnvelope(
                id: F.flowUUID, sourceAppAuditToken: F.auditToken, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1",
                observedAt: F.date), version: \.version, carries: provider),
        Request(
            ProviderReport(flowID: F.flowUUID, disposition: .allow, observation: .init(sequence: 1, observedAt: F.date, sent: 0, received: 0)),
            version: \.version, carries: provider),
        Request(
            DNSObservationEnvelope(
                appAuditToken: F.auditToken, query: Data(), response: Data(), resolverHost: "h", resolverPort: 53, resolverTransport: .udp),
            version: \.version, carries: provider),
        Request(F.metricsReport, version: \.version, carries: provider),
        Request(DNSLogBatch(entries: []), version: \.version, carries: provider),
        Request(DNSBlockRequest(queries: []), version: \.version, carries: provider),
        Request(ProcessLifecycleBatch(events: []), version: \.version, carries: WireVersion.lifecycle)
    ]

    @Test("the initial version is 1")
    func initialVersionIsOne() {
        #expect(WireVersion.initial == 1)
    }

    /// Pins CC-SVC-06: every request family carries its version, and a request without the field decodes as the initial version.
    @Test("a request carries its family version, and decodes without the field as the initial version", arguments: requests)
    func requestCarriesItsFamilyVersionAndDecodesWithoutIt(request: Request) throws {
        let decoded = try request.decode()
        #expect(decoded.current == request.expected)
        #expect(decoded.old == WireVersion.initial)
    }
}
