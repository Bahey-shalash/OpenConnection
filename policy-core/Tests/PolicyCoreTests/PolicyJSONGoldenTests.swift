import Foundation
import XCTest
@testable import PolicyCore

/// The `Codable` layout of the rule model (`Configuration`, `Policy`, `Rule` and their parts) and its raw enumeration strings,
/// as the configuration store, the app's local file, the CLI and the importers write them.
final class PolicyJSONGoldenTests: XCTestCase {
    private static let topic = "PolicyJSON"
    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
    private func object(_ value: Any?) throws -> [String: Any] { try XCTUnwrap(value as? [String: Any]) }

    /// Pins invariants.md D09: the golden configuration encodes to the committed bytes, and the committed bytes decode to it.
    func testFullyPopulatedConfigurationMatchesTheGoldenBothWays() throws {
        let configuration = GoldenConfiguration.make()
        try configuration.validate()
        let produced = try GoldenFile.json(configuration)
        try GoldenFile.assertMatches(produced, Self.topic, "configuration.json")

        let decoded = try decoder().decode(Configuration.self, from: try GoldenFile.input(Self.topic, "configuration.json"))
        try decoded.validate()
        XCTAssertEqual(try GoldenFile.json(decoded), produced, "decode then encode reproduces the golden")
        let full = try XCTUnwrap(decoded.policy.rules.first { $0.id == "r-full" })
        XCTAssertEqual(full.lifetime?.deadline, GoldenConfiguration.deadline)
        XCTAssertEqual(full.ports?.map { [$0.lower, $0.upper] }, [[443, 443], [8000, 8100]])
        XCTAssertEqual(full.process?.identifyingProperty, "/Applications/Example.app/Contents/MacOS/Example")
        XCTAssertEqual(decoded.policy.groups?.first { $0.id == "mine" }?.disabledInProfiles, ["work"])
        XCTAssertEqual(decoded.profiles.first?.networks.first?.vpnRemoteHostname, "vpn.example")
    }

    /// Pins invariants.md D09: every Swift property name is a key, and a nil optional is left out rather than written as null.
    func testKeysAreThePropertyNamesAndNilOptionalsAreOmitted() throws {
        let root = try object(JSONSerialization.jsonObject(with: GoldenFile.input(Self.topic, "configuration.json")))
        XCTAssertEqual(Set(root.keys), ["policy", "profiles"])
        let policy = try object(root["policy"])
        XCTAssertEqual(Set(policy.keys), ["rules", "groups", "mode", "filterEnabled", "localNetworkAddresses", "broadcastAddresses"])
        let rules = try XCTUnwrap(policy["rules"] as? [[String: Any]])
        let ruleKeys = rules.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        XCTAssertEqual(
            ruleKeys,
            [
                "id", "action", "enabled", "priority", "groupID", "profileID", "process", "helper", "userID", "direction", "transport", "protocolNumber",
                "notes", "requiresLocalIdentityBaseline", "ports", "destination", "lifetime", "hideFromMonitor", "notify", "playSound", "presentation",
                "isApproved", "bpfTarget", "notificationCondition"
            ])
        let minimal = try XCTUnwrap(rules.first { $0["id"] as? String == "r-min" })
        XCTAssertEqual(Set(minimal.keys), ["id", "action", "priority"], "Rule.init writes priority 0; every other optional is omitted")
        let full = try XCTUnwrap(rules.first { $0["id"] as? String == "r-full" })
        XCTAssertEqual(Set(try object(full["process"]).keys), ["path", "requireTrustedSignature", "identifyingProperty"])
        XCTAssertEqual(Set(try object(full["destination"]).keys), ["kind", "values"])
        XCTAssertEqual(Set(try object(full["lifetime"]).keys), ["kind", "deadline"])
        XCTAssertEqual(try object(full["lifetime"])["deadline"] as? String, "2030-03-17T17:46:40Z", "ISO 8601, whole seconds, UTC")
        XCTAssertEqual((full["ports"] as? [[String: Int]])?.first, ["lower": 443, "upper": 443])
        let groups = try XCTUnwrap(policy["groups"] as? [[String: Any]])
        XCTAssertEqual(
            Set(try XCTUnwrap(groups.first { $0["id"] as? String == "ads" }).keys),
            ["id", "enabled", "isBlocklist", "name", "descriptionText", "disabledDomains", "disabledHosts", "disabledIPRanges"])
        XCTAssertEqual(Set(try XCTUnwrap(groups.first { $0["id"] as? String == "empty" }).keys), ["id", "enabled", "isBlocklist"])
        let profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        XCTAssertEqual(Set(try XCTUnwrap(profiles.first).keys), ["id", "name", "mode", "priority", "networks"])
    }

    /// Pins invariants.md D10: every stored raw string of the model's enumerations, and the vendor's stored lifetime values.
    func testEnumerationRawStringsMatchTheGolden() throws {
        struct Enumerations: Codable, Equatable {
            var action: [Action] = [.allow, .deny, .ask]
            var direction: [Direction] = [.incoming, .outgoing]
            var transport: [Transport] = [.tcp, .udp, .icmp, .other]
            var operationMode: [OperationMode] = [.interactive, .silentAllow, .silentDeny]
            var destinationKind: [DestinationKind] = [.any, .host, .domain, .ip, .cidr, .localNetwork, .multicast, .broadcast, .bonjour]
            var lifetimeKind: [LifetimeKind] = [.forever, .once, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin]
            var presentationKind: [PresentationKind] = [.hideFromMonitor, .notify, .playSound]
            var notificationCondition: [NotificationCondition] = [.always, .allowedOnly, .deniedOnly]
            var vendorStoredLifetime: [String: Int] = [:]
        }
        var produced = Enumerations()
        for kind in produced.lifetimeKind { if let value = kind.vendorStoredValue { produced.vendorStoredLifetime[kind.rawValue] = value } }
        try GoldenFile.assertMatches(try GoldenFile.json(produced), Self.topic, "enumerations.json")
        let decoded = try JSONDecoder().decode(Enumerations.self, from: try GoldenFile.input(Self.topic, "enumerations.json"))
        XCTAssertEqual(decoded, produced, "every committed raw string still decodes")
        for (name, value) in decoded.vendorStoredLifetime { XCTAssertEqual(LifetimeKind(vendorStoredValue: value)?.rawValue, name) }
        XCTAssertNil(LifetimeKind.once.vendorStoredValue, "once is never stored by the vendor")
    }

    /// Pins TST-CORE-02 (`Examples/demo.json`, a hand-written policy file of the CLI): it still decodes and evaluates as documented.
    func testDemoPolicyFileStillDecodesAndEvaluates() throws {
        struct Input: Decodable {
            var policy: Policy
            var flows: [Flow]
        }
        let url = GoldenFile.root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/demo.json")
        let input = try decoder().decode(Input.self, from: Data(contentsOf: url))
        var engine = try PolicyEngine(policy: input.policy)
        XCTAssertEqual(input.flows.map { engine.evaluate($0).action }, [.allow, .deny])
        XCTAssertEqual(input.flows.map { engine.evaluate($0).ruleID }, ["explicit-override", "block-example"])
    }
}
