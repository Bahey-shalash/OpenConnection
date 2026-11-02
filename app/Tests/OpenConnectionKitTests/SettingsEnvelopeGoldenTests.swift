import Foundation
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// The settings object the app keeps in the service's encrypted copy: `SettingsEnvelope {schema, settings, groups, rules}`.
@MainActor struct SettingsEnvelopeGoldenTests {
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
    @Test("the envelope encodes to the committed bytes")
    func envelopeEncodesToTheCommittedBytes() throws {
        try GoldenFile.expectBytes(pushEncoder().encode(envelope()), "SettingsEnvelope", "envelope.json")
    }

    /// Pins invariants.md D25: the committed envelope decodes with schema 1, the settings, and compact metadata of the three members.
    @Test("the committed envelope decodes")
    func committedEnvelopeDecodes() throws {
        let decoded = try SettingsEnvelope.decode(GoldenFile.read("SettingsEnvelope", "envelope.json"))
        #expect(decoded.schema == 1)
        #expect(decoded.settings == FixedAppState.settings())
        #expect(decoded.groups["GROUP-LIST"]?.builtInID == "ads")
        #expect(decoded.groups["GROUP-LOCAL"]?.kind == .local)
        #expect(decoded.rules["RULE-A"] == SettingsEnvelope.CompactRule(created: FixedAppState.created, modified: FixedAppState.modified, approved: true))
        #expect(decoded.rules["RULE-B"]?.approved == false)
        let object = try #require(JSONSerialization.jsonObject(with: GoldenFile.read("SettingsEnvelope", "envelope.json")) as? [String: Any])
        #expect(object.keys.sorted() == ["groups", "rules", "schema", "settings"])
        let rule = try #require((object["rules"] as? [String: [String: Any]])?["RULE-A"])
        #expect(rule.keys.sorted() == ["approved", "created", "modified"], "usage counts are not in the envelope")
    }

    /// Pins invariants.md D25: what the store pushes has the three members, no metadata for blocklist rules and no usage counts.
    @Test("a push carries the three members and no blocklist metadata")
    func pushCarriesTheThreeMembersAndNoBlocklistMetadata() async throws {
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
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["schema"] as? Int == 1)
        #expect(Set(object.keys) == ["schema", "settings", "groups", "rules"])
        let rules = try #require(object["rules"] as? [String: [String: Any]])
        #expect(Set(rules.keys) == ["rule-a"], "the blocklist entry carries no metadata")
        #expect(Set(try #require(rules["rule-a"]).keys) == ["created", "modified", "approved"])
        let settings = try #require(object["settings"] as? [String: Any])
        #expect((settings["alert"] as? [String: Any])?["timeoutSeconds"] as? Int == 77)
        #expect((object["groups"] as? [String: Any])?.count == 1)
        #expect(throws: Never.self) { try SettingsEnvelope.decode(data) }
    }
}
