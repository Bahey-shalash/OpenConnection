import PortsTestSupport
import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// The settings object the app keeps in the service's encrypted copy: `SettingsEnvelope {schema, settings, groups, rules}`.
@MainActor final class SettingsEnvelopeGoldenTests: XCTestCase {
    private func envelope() -> SettingsEnvelope {
        let state = FixedAppState.state()
        var compact: [String: SettingsEnvelope.CompactRule] = [:]
        for (id, m) in state.ruleMetadata { compact[id] = .init(created: m.createdAt, modified: m.modifiedAt, approved: m.approved) }
        return SettingsEnvelope(settings: state.settings, groups: state.groupMetadata, rules: compact)
    }
    /// The encoder `RuleStore.performSettingsPush` uses.
    private func pushEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Pins invariants.md D25: the envelope's bytes (schema 1, sorted keys, ISO 8601) match the committed file.
    func testTheEnvelopeEncodesToTheCommittedBytes() throws {
        try LegacyGoldenFile.assertMatches(pushEncoder().encode(envelope()), "SettingsEnvelope", "envelope.json")
    }

    /// Pins invariants.md D25: the committed envelope decodes with schema 1, the settings, and compact metadata of the three members.
    func testTheCommittedEnvelopeDecodes() throws {
        let decoded = try SettingsEnvelope.decode(LegacyGoldenFile.read("SettingsEnvelope", "envelope.json"))
        XCTAssertEqual(decoded.schema, 1)
        XCTAssertEqual(decoded.settings, FixedAppState.settings())
        XCTAssertEqual(decoded.groups["GROUP-LIST"]?.builtInID, "ads")
        XCTAssertEqual(decoded.groups["GROUP-LOCAL"]?.kind, .local)
        XCTAssertEqual(
            decoded.rules["RULE-A"], SettingsEnvelope.CompactRule(created: FixedAppState.created, modified: FixedAppState.modified, approved: true))
        XCTAssertEqual(decoded.rules["RULE-B"]?.approved, false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: LegacyGoldenFile.read("SettingsEnvelope", "envelope.json")) as? [String: Any])
        XCTAssertEqual(object.keys.sorted(), ["groups", "rules", "schema", "settings"])
        let rule = try XCTUnwrap((object["rules"] as? [String: [String: Any]])?["RULE-A"])
        XCTAssertEqual(rule.keys.sorted(), ["approved", "created", "modified"], "usage counts are not in the envelope")
    }

    /// Pins invariants.md D25: what the store pushes has the three members, no metadata for blocklist rules and no usage counts.
    func testAPushCarriesTheThreeMembersAndNoBlocklistMetadata() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let clock = ManualClock()
        let store = makeStore(clock)
        await store.attach(backend)
        try store.add(domainRule(.allow, "example.org", id: "rule-a"))
        _ = try store.importBlocklist(Data("ads.example.com\n".utf8), name: "Ads")
        store.recordUse(ruleID: "rule-a")
        await store.flushRemote()
        store.settings.alert.timeoutSeconds = 77
        await store.pushSettingsNow()
        let data = await backend.settingsData
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schema"] as? Int, 1)
        XCTAssertEqual(Set(object.keys), ["schema", "settings", "groups", "rules"])
        let rules = try XCTUnwrap(object["rules"] as? [String: [String: Any]])
        XCTAssertEqual(Set(rules.keys), ["rule-a"], "the blocklist entry carries no metadata")
        XCTAssertEqual(Set(try XCTUnwrap(rules["rule-a"]).keys), ["created", "modified", "approved"])
        let settings = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual((settings["alert"] as? [String: Any])?["timeoutSeconds"] as? Int, 77)
        XCTAssertEqual((object["groups"] as? [String: Any])?.count, 1)
        XCTAssertNoThrow(try SettingsEnvelope.decode(data))
    }
}
